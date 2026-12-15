// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPropertyToken} from "./interfaces/IPropertyToken.sol";
import {IRentDistributor} from "./interfaces/IRentDistributor.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title RentDistributor
/// @notice Reparte el alquiler del inmueble (en USDC) entre los titulares del PropertyToken en proporción
///         a los tokens que tenían en el momento de cada depósito. Cada inversor retira lo suyo con `claim()`
///         (patrón *pull payment*): el contrato nunca recorre la lista de inversores ni les envía fondos.
/// @dev Algoritmo de "acumulador por token" (el mismo que usan los contratos de staking rewards):
///      - `rentPerTokenStored` acumula cuánto USDC ha correspondido a cada unidad de token desde el inicio,
///        escalado por PRECISION.
///      - Para cada cuenta se guarda el valor del acumulador en su última liquidación (`rentPerTokenPaid`).
///      - Lo pendiente de una cuenta = balance × (acumulador actual − acumulador en su última liquidación).
///      - El token llama a `updateAccounts` ANTES de cambiar balances, así el reparto pasado se calcula
///        con el balance antiguo. Coste O(1) por transferencia, independientemente del número de inversores.
///      Lo pendiente se guarda escalado (`_accruedScaled`) para no perder decimales en cada liquidación;
///      solo se redondea hacia abajo al pagar, y la fracción sobrante se conserva para el siguiente claim.
///
///      NO es actualizable a propósito: custodia el USDC de los inversores y nadie (ni la multisig ni el
///      timelock) puede cambiar su lógica ni retirar ese saldo. Ante un incidente, el guardián puede pausar
///      depósitos y cobros; los hooks del token nunca se pausan para no bloquear las transferencias.
contract RentDistributor is IRentDistributor, AccessControl, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Puede depositar rentas (el gestor de la propiedad / la SPV).
    bytes32 public constant DEPOSITOR_ROLE = keccak256("DEPOSITOR_ROLE");
    /// @notice Puede pausar depósitos y cobros en una emergencia (multisig, sin timelock).
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");

    uint256 private constant PRECISION = 1e18;

    IPropertyToken public immutable propertyToken;
    IERC20 public immutable paymentToken;

    /// @notice Renta acumulada por unidad de token, escalada por PRECISION.
    uint256 public rentPerTokenStored;
    /// @dev Resto de la división en cada depósito; se suma al siguiente para no perder "polvo".
    uint256 private _depositRemainder;

    uint256 public totalDeposited;
    uint256 public totalClaimed;

    mapping(address account => uint256) public rentPerTokenPaid;
    mapping(address account => uint256) private _accruedScaled;

    event RentDeposited(address indexed depositor, uint256 amount, uint256 rentPerTokenStored);
    event SurplusDistributed(address indexed depositor, uint256 amount, uint256 rentPerTokenStored);
    event RentClaimed(address indexed account, uint256 amount);
    event AccountMigrated(address indexed from, address indexed to, uint256 amountScaled);
    event ERC20Recovered(address indexed token, address indexed to, uint256 amount);

    error ZeroAddress();
    error ZeroAmount();
    error OnlyToken();
    error NoTokenSupply();
    error NothingToClaim();
    error NotVerified(address account);
    error WalletIsFrozen(address account);
    error CannotRecoverPaymentToken();

    modifier onlyToken() {
        if (msg.sender != address(propertyToken)) revert OnlyToken();
        _;
    }

    constructor(address admin, IPropertyToken propertyToken_, IERC20 paymentToken_) {
        if (admin == address(0) || address(propertyToken_) == address(0) || address(paymentToken_) == address(0)) {
            revert ZeroAddress();
        }
        propertyToken = propertyToken_;
        paymentToken = paymentToken_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    /// @inheritdoc IRentDistributor
    function token() external view returns (address) {
        return address(propertyToken);
    }

    // ------------------------------------------------------------------
    // Depósito de rentas (DEPOSITOR_ROLE)
    // ------------------------------------------------------------------

    /// @notice Deposita `amount` USDC de alquiler para repartir entre los titulares actuales.
    /// @dev Requiere `approve` previo. Se contabiliza lo realmente recibido (protección frente a tokens con
    ///      comisión por transferencia; USDC no la tiene, pero no cuesta nada ser robusto).
    function depositRent(uint256 amount) external nonReentrant whenNotPaused onlyRole(DEPOSITOR_ROLE) {
        if (amount == 0) revert ZeroAmount();
        uint256 supply = propertyToken.totalSupply();
        if (supply == 0) revert NoTokenSupply();

        uint256 balanceBefore = paymentToken.balanceOf(address(this));
        paymentToken.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = paymentToken.balanceOf(address(this)) - balanceBefore;
        if (received == 0) revert ZeroAmount();

        _distribute(received, supply);
        emit RentDeposited(msg.sender, received, rentPerTokenStored);
    }

    /// @notice Reparte como renta el USDC que haya llegado al contrato sin pasar por `depositRent`
    ///         (transferencias directas por error). Sin esta función quedaría bloqueado para siempre:
    ///         `recoverERC20` no permite sacar el token de pago, a propósito.
    function distributeSurplus() external nonReentrant whenNotPaused onlyRole(DEPOSITOR_ROLE) {
        uint256 supply = propertyToken.totalSupply();
        if (supply == 0) revert NoTokenSupply();
        uint256 surplus = surplusBalance();
        if (surplus == 0) revert ZeroAmount();

        _distribute(surplus, supply);
        emit SurplusDistributed(msg.sender, surplus, rentPerTokenStored);
    }

    /// @notice USDC del contrato que no está contabilizado como renta (llegó por transferencia directa).
    function surplusBalance() public view returns (uint256) {
        return paymentToken.balanceOf(address(this)) - (totalDeposited - totalClaimed);
    }

    // ------------------------------------------------------------------
    // Cobro (inversores)
    // ------------------------------------------------------------------

    /// @notice Retira todas las rentas pendientes del llamante.
    /// @dev Requiere KYC vigente y wallet no congelada: no se pagan fondos a wallets no autorizadas (AML).
    ///      Sigue checks-effects-interactions + nonReentrant.
    function claim() external nonReentrant whenNotPaused returns (uint256 amount) {
        if (!propertyToken.identityRegistry().isVerified(msg.sender)) revert NotVerified(msg.sender);
        if (propertyToken.isFrozen(msg.sender)) revert WalletIsFrozen(msg.sender);

        _updateAccount(msg.sender);
        uint256 scaled = _accruedScaled[msg.sender];
        amount = scaled / PRECISION;
        if (amount == 0) revert NothingToClaim();

        _accruedScaled[msg.sender] = scaled % PRECISION;
        totalClaimed += amount;
        emit RentClaimed(msg.sender, amount);

        paymentToken.safeTransfer(msg.sender, amount);
    }

    /// @notice USDC que `account` puede retirar ahora mismo.
    function claimable(address account) external view returns (uint256) {
        return (_accruedScaled[account] + _pendingScaled(account)) / PRECISION;
    }

    // ------------------------------------------------------------------
    // Hooks del token
    // ------------------------------------------------------------------

    /// @inheritdoc IRentDistributor
    function updateAccounts(address a, address b) external onlyToken {
        if (a != address(0)) _updateAccount(a);
        if (b != address(0) && b != a) _updateAccount(b);
    }

    /// @inheritdoc IRentDistributor
    function migrateAccount(address from, address to) external onlyToken {
        _updateAccount(from);
        _updateAccount(to);
        uint256 amountScaled = _accruedScaled[from];
        _accruedScaled[from] = 0;
        _accruedScaled[to] += amountScaled;
        emit AccountMigrated(from, to, amountScaled);
    }

    // ------------------------------------------------------------------
    // Emergencia (GUARDIAN_ROLE)
    // ------------------------------------------------------------------

    function pause() external onlyRole(GUARDIAN_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(GUARDIAN_ROLE) {
        _unpause();
    }

    // ------------------------------------------------------------------
    // Administración
    // ------------------------------------------------------------------

    /// @notice Rescata tokens enviados por error al contrato. Nunca permite sacar el token de pago:
    ///         ese saldo pertenece a los inversores.
    function recoverERC20(IERC20 token_, address to, uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(token_) == address(paymentToken)) revert CannotRecoverPaymentToken();
        if (to == address(0)) revert ZeroAddress();
        token_.safeTransfer(to, amount);
        emit ERC20Recovered(address(token_), to, amount);
    }

    // ------------------------------------------------------------------
    // Internas
    // ------------------------------------------------------------------

    /// @dev Suma `amount` al acumulador. El resto de la división se arrastra al siguiente reparto.
    function _distribute(uint256 amount, uint256 supply) private {
        uint256 scaled = amount * PRECISION + _depositRemainder;
        rentPerTokenStored += scaled / supply;
        _depositRemainder = scaled % supply;
        totalDeposited += amount;
    }

    function _pendingScaled(address account) private view returns (uint256) {
        return propertyToken.balanceOf(account) * (rentPerTokenStored - rentPerTokenPaid[account]);
    }

    function _updateAccount(address account) private {
        uint256 current = rentPerTokenStored;
        if (rentPerTokenPaid[account] == current) return;
        _accruedScaled[account] += _pendingScaled(account);
        rentPerTokenPaid[account] = current;
    }
}
