// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ICompliance} from "./interfaces/ICompliance.sol";
import {IIdentityRegistry} from "./interfaces/IIdentityRegistry.sol";
import {IPropertyToken} from "./interfaces/IPropertyToken.sol";
import {IRentDistributor} from "./interfaces/IRentDistributor.sol";
import {UpgradeableAccessControl} from "./utils/UpgradeableAccessControl.sol";
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title PropertyToken
/// @notice Token de participación en un inmueble que pertenece a una SPV. Cada token representa una
///         fracción de la propiedad y da derecho a la parte proporcional del alquiler (ver RentDistributor).
/// @dev Security token permisionado, inspirado en ERC-3643 (T-REX), actualizable con UUPS:
///      - Solo wallets verificadas en el IdentityRegistry pueden recibir tokens.
///      - Cada transferencia entre inversores pasa por PropertyCompliance.
///      - El agente puede pausar, congelar wallets o parte de sus tokens, forzar transferencias
///        (orden judicial, herencia) y recuperar tokens de una wallet perdida.
///      - El guardián (multisig, sin timelock) puede pausar y retirar el rol a un agente comprometido.
///      Las funciones de agente se saltan las reglas de compliance a propósito: son la vía legal
///      para corregir situaciones excepcionales y por eso deben estar en manos de una multisig.
///
///      INVARIANTE PARA FUTURAS VERSIONES: todo movimiento de balance debe pasar por `_update`, que avisa
///      al RentDistributor ANTES y al compliance DESPUÉS. Una versión que rompa esto descuadra el reparto.
contract PropertyToken is IPropertyToken, UpgradeableAccessControl, ERC20Upgradeable, PausableUpgradeable {
    bytes32 public constant AGENT_ROLE = keccak256("AGENT_ROLE");
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");

    /// @custom:storage-location erc7201:rwa.storage.PropertyToken
    struct PropertyTokenStorage {
        IIdentityRegistry identityRegistry;
        ICompliance compliance;
        IRentDistributor rentDistributor;
        uint8 decimals;
        mapping(address wallet => bool) frozen;
        mapping(address wallet => uint256) frozenTokens;
        uint256 maxSupply;
    }

    // keccak256(abi.encode(uint256(keccak256("rwa.storage.PropertyToken")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant PROPERTY_TOKEN_STORAGE =
        0xd4737aa09f69e2ca8119986beec815a9c452f22a63b739f1f9a3db0267c9f100;

    event IdentityRegistrySet(address indexed registry);
    event ComplianceSet(address indexed compliance);
    event RentDistributorSet(address indexed distributor);
    event MaxSupplySet(uint256 maxSupply);
    event AddressFrozen(address indexed wallet, bool indexed frozen, address indexed agent);
    event TokensFrozen(address indexed wallet, uint256 amount);
    event TokensUnfrozen(address indexed wallet, uint256 amount);
    event ForcedTransfer(address indexed from, address indexed to, uint256 amount, address indexed agent);
    event RecoverySuccess(address indexed lostWallet, address indexed newWallet, uint256 amount);
    event AgentRevokedByGuardian(address indexed agent, address indexed guardian);

    error RecipientNotVerified(address wallet);
    error WalletIsFrozen(address wallet);
    error InsufficientUnfrozenBalance(address wallet, uint256 available, uint256 requested);
    error TransferNotCompliant(uint8 restrictionCode);
    error FreezeExceedsBalance(address wallet, uint256 balance, uint256 frozen);
    error UnfreezeExceedsFrozen(address wallet, uint256 frozen, uint256 requested);
    error RentDistributorAlreadySet();
    error InvalidRentDistributor();
    error NothingToRecover();
    error LengthMismatch();
    error MaxSupplyExceeded(uint256 maxSupply, uint256 requestedSupply);
    error MaxSupplyBelowTotalSupply(uint256 maxSupply, uint256 totalSupply);
    error UnauthorizedPauser(address account);

    modifier onlyAgentOrGuardian() {
        if (!hasRole(AGENT_ROLE, msg.sender) && !hasRole(GUARDIAN_ROLE, msg.sender)) {
            revert UnauthorizedPauser(msg.sender);
        }
        _;
    }

    function initialize(
        string calldata name_,
        string calldata symbol_,
        uint8 decimals_,
        address admin,
        IIdentityRegistry identityRegistry_,
        ICompliance compliance_
    ) external initializer {
        if (address(identityRegistry_) == address(0) || address(compliance_) == address(0)) {
            revert ZeroAddress();
        }
        __UpgradeableAccessControl_init(admin);
        __ERC20_init(name_, symbol_);
        __Pausable_init();

        PropertyTokenStorage storage $ = _getStorage();
        $.decimals = decimals_;
        $.identityRegistry = identityRegistry_;
        $.compliance = compliance_;
        emit IdentityRegistrySet(address(identityRegistry_));
        emit ComplianceSet(address(compliance_));
    }

    /// @inheritdoc UpgradeableAccessControl
    function version() external pure virtual override returns (string memory) {
        return "1.0.0";
    }

    // ------------------------------------------------------------------
    // Configuración (DEFAULT_ADMIN_ROLE = timelock)
    // ------------------------------------------------------------------

    /// @notice Cambia el registro de identidades (p. ej. migración de proveedor de KYC).
    function setIdentityRegistry(IIdentityRegistry registry) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(registry) == address(0)) revert ZeroAddress();
        _getStorage().identityRegistry = registry;
        emit IdentityRegistrySet(address(registry));
    }

    /// @notice Número máximo de participaciones que pueden existir (las de la SPV).
    /// @dev Limita el daño de un agente comprometido: no puede emitir por encima de este tope para diluir a los
    ///      inversores. Vale 0 tras `initialize` (seguro por defecto: no se puede emitir hasta fijarlo) y solo
    ///      el admin (timelock) puede cambiarlo, nunca por debajo del supply actual.
    function setMaxSupply(uint256 maxSupply_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        uint256 supply = totalSupply();
        if (maxSupply_ < supply) revert MaxSupplyBelowTotalSupply(maxSupply_, supply);
        _getStorage().maxSupply = maxSupply_;
        emit MaxSupplySet(maxSupply_);
    }

    /// @notice Conecta el distribuidor de rentas. Solo una vez.
    /// @dev Si se pudiera cambiar, el distribuidor antiguo dejaría de recibir los hooks de balance y
    ///      calcularía mal lo que se debe a cada inversor. Por eso es "set-once".
    function setRentDistributor(IRentDistributor distributor) external onlyRole(DEFAULT_ADMIN_ROLE) {
        PropertyTokenStorage storage $ = _getStorage();
        if (address($.rentDistributor) != address(0)) revert RentDistributorAlreadySet();
        if (address(distributor) == address(0)) revert ZeroAddress();
        if (distributor.token() != address(this)) revert InvalidRentDistributor();
        $.rentDistributor = distributor;
        emit RentDistributorSet(address(distributor));
    }

    // ------------------------------------------------------------------
    // ERC-20
    // ------------------------------------------------------------------

    function decimals() public view override returns (uint8) {
        return _getStorage().decimals;
    }

    /// @notice Transferencia entre inversores: aplica todas las reglas.
    function transfer(address to, uint256 amount) public override(ERC20Upgradeable, IERC20) returns (bool) {
        _checkTransfer(msg.sender, to, amount);
        return super.transfer(to, amount);
    }

    /// @notice Transferencia delegada (allowance): aplica todas las reglas.
    function transferFrom(address from, address to, uint256 amount)
        public
        override(ERC20Upgradeable, IERC20)
        returns (bool)
    {
        _checkTransfer(from, to, amount);
        return super.transferFrom(from, to, amount);
    }

    // ------------------------------------------------------------------
    // Emisión y quema (AGENT_ROLE)
    // ------------------------------------------------------------------

    /// @notice Emite tokens a un inversor verificado (p. ej. tras recibir su aportación en la SPV).
    /// @dev Se permite aunque el token esté pausado: la emisión inicial suele hacerse con el token pausado.
    function mint(address to, uint256 amount) external onlyRole(AGENT_ROLE) {
        _mintChecked(to, amount);
    }

    function batchMint(address[] calldata to, uint256[] calldata amounts) external onlyRole(AGENT_ROLE) {
        uint256 len = to.length;
        if (len != amounts.length) revert LengthMismatch();
        for (uint256 i; i < len; ++i) {
            _mintChecked(to[i], amounts[i]);
        }
    }

    /// @notice Quema tokens (recompra, amortización, venta del inmueble). Descongela lo necesario.
    function burn(address from, uint256 amount) external onlyRole(AGENT_ROLE) {
        _unfreezeIfNeeded(from, amount);
        _burn(from, amount);
    }

    // ------------------------------------------------------------------
    // Pausa (AGENT_ROLE o GUARDIAN_ROLE)
    // ------------------------------------------------------------------

    function pause() external onlyAgentOrGuardian {
        _pause();
    }

    function unpause() external onlyAgentOrGuardian {
        _unpause();
    }

    // ------------------------------------------------------------------
    // Acciones de agente (AGENT_ROLE)
    // ------------------------------------------------------------------

    /// @notice Congela o descongela por completo una wallet (no puede enviar ni recibir).
    function setAddressFrozen(address wallet, bool freeze) external onlyRole(AGENT_ROLE) {
        _getStorage().frozen[wallet] = freeze;
        emit AddressFrozen(wallet, freeze, msg.sender);
    }

    /// @notice Congela una parte de los tokens de una wallet (p. ej. embargo parcial).
    function freezePartialTokens(address wallet, uint256 amount) external onlyRole(AGENT_ROLE) {
        PropertyTokenStorage storage $ = _getStorage();
        uint256 newFrozen = $.frozenTokens[wallet] + amount;
        uint256 balance = balanceOf(wallet);
        if (newFrozen > balance) revert FreezeExceedsBalance(wallet, balance, newFrozen);
        $.frozenTokens[wallet] = newFrozen;
        emit TokensFrozen(wallet, amount);
    }

    function unfreezePartialTokens(address wallet, uint256 amount) external onlyRole(AGENT_ROLE) {
        PropertyTokenStorage storage $ = _getStorage();
        uint256 frozen = $.frozenTokens[wallet];
        if (amount > frozen) revert UnfreezeExceedsFrozen(wallet, frozen, amount);
        $.frozenTokens[wallet] = frozen - amount;
        emit TokensUnfrozen(wallet, amount);
    }

    /// @notice Transferencia forzada: ignora pausa, congelación y reglas de compliance.
    ///         El destinatario sí debe estar verificado.
    function forcedTransfer(address from, address to, uint256 amount) external onlyRole(AGENT_ROLE) returns (bool) {
        if (!_getStorage().identityRegistry.isVerified(to)) revert RecipientNotVerified(to);
        _unfreezeIfNeeded(from, amount);
        emit ForcedTransfer(from, to, amount, msg.sender);
        _transfer(from, to, amount);
        return true;
    }

    /// @notice Recupera todos los tokens de una wallet perdida o comprometida y los mueve a una nueva wallet
    ///         del mismo inversor. Se conservan la congelación y las rentas pendientes de cobro.
    /// @dev El agente debe haber verificado antes (off-chain) que ambas wallets pertenecen al mismo inversor
    ///      y registrado la nueva en el IdentityRegistry.
    function recoveryAddress(address lostWallet, address newWallet) external onlyRole(AGENT_ROLE) returns (bool) {
        PropertyTokenStorage storage $ = _getStorage();
        uint256 balance = balanceOf(lostWallet);
        if (balance == 0) revert NothingToRecover();
        if (!$.identityRegistry.isVerified(newWallet)) revert RecipientNotVerified(newWallet);

        uint256 frozenAmount = $.frozenTokens[lostWallet];
        bool wasFrozen = $.frozen[lostWallet];

        // Efectos y eventos primero; las llamadas externas (hooks de compliance y distribuidor) al final.
        $.frozenTokens[lostWallet] = 0;
        if (frozenAmount != 0) {
            $.frozenTokens[newWallet] += frozenAmount;
            emit TokensFrozen(newWallet, frozenAmount);
        }
        if (wasFrozen) {
            $.frozen[newWallet] = true;
            emit AddressFrozen(newWallet, true, msg.sender);
        }
        emit RecoverySuccess(lostWallet, newWallet, balance);

        _transfer(lostWallet, newWallet, balance);

        IRentDistributor distributor = $.rentDistributor;
        if (address(distributor) != address(0)) distributor.migrateAccount(lostWallet, newWallet);
        return true;
    }

    // ------------------------------------------------------------------
    // Emergencia (GUARDIAN_ROLE)
    // ------------------------------------------------------------------

    /// @notice Retira AGENT_ROLE sin esperar al timelock (agente comprometido).
    /// @dev El guardián solo puede quitar, nunca conceder roles: conceder sigue pasando por el timelock.
    function emergencyRevokeAgent(address agent) external onlyRole(GUARDIAN_ROLE) {
        _revokeRole(AGENT_ROLE, agent);
        emit AgentRevokedByGuardian(agent, msg.sender);
    }

    // ------------------------------------------------------------------
    // Lectura
    // ------------------------------------------------------------------

    /// @inheritdoc IPropertyToken
    function identityRegistry() external view returns (IIdentityRegistry) {
        return _getStorage().identityRegistry;
    }

    function compliance() external view returns (ICompliance) {
        return _getStorage().compliance;
    }

    function rentDistributor() external view returns (IRentDistributor) {
        return _getStorage().rentDistributor;
    }

    function maxSupply() external view returns (uint256) {
        return _getStorage().maxSupply;
    }

    /// @inheritdoc IPropertyToken
    function isFrozen(address wallet) external view returns (bool) {
        return _getStorage().frozen[wallet];
    }

    /// @inheritdoc IPropertyToken
    function getFrozenTokens(address wallet) external view returns (uint256) {
        return _getStorage().frozenTokens[wallet];
    }

    // ------------------------------------------------------------------
    // Internas
    // ------------------------------------------------------------------

    /// @dev Comprobaciones de una transferencia "normal" entre inversores.
    function _checkTransfer(address from, address to, uint256 amount) private view {
        _requireNotPaused();
        PropertyTokenStorage storage $ = _getStorage();
        if ($.frozen[from]) revert WalletIsFrozen(from);
        if ($.frozen[to]) revert WalletIsFrozen(to);

        uint256 available = balanceOf(from) - $.frozenTokens[from];
        if (amount > available) revert InsufficientUnfrozenBalance(from, available, amount);

        if (!$.identityRegistry.isVerified(to)) revert RecipientNotVerified(to);

        uint8 code = $.compliance.detectTransferRestriction(from, to, amount);
        if (code != 0) revert TransferNotCompliant(code);
    }

    function _mintChecked(address to, uint256 amount) private {
        PropertyTokenStorage storage $ = _getStorage();
        if (!$.identityRegistry.isVerified(to)) revert RecipientNotVerified(to);
        uint256 newSupply = totalSupply() + amount;
        if (newSupply > $.maxSupply) revert MaxSupplyExceeded($.maxSupply, newSupply);
        uint8 code = $.compliance.detectTransferRestriction(address(0), to, amount);
        if (code != 0) revert TransferNotCompliant(code);
        _mint(to, amount);
    }

    /// @dev Si `amount` supera los tokens libres, descongela la diferencia (para burn / forcedTransfer).
    ///      Mantiene el invariante: tokens congelados <= balance.
    function _unfreezeIfNeeded(address wallet, uint256 amount) private {
        uint256 balance = balanceOf(wallet);
        if (amount > balance) revert ERC20InsufficientBalance(wallet, balance, amount);
        PropertyTokenStorage storage $ = _getStorage();
        uint256 frozen = $.frozenTokens[wallet];
        uint256 free = balance - frozen;
        if (amount > free) {
            uint256 toUnfreeze = amount - free;
            $.frozenTokens[wallet] = frozen - toUnfreeze;
            emit TokensUnfrozen(wallet, toUnfreeze);
        }
    }

    /// @dev Punto único por el que pasan mint, burn y todas las transferencias (OpenZeppelin v5).
    ///      1. ANTES de mover balances: el distribuidor liquida las rentas de ambas cuentas con el balance antiguo.
    ///      2. Se mueven los balances.
    ///      3. DESPUÉS: el compliance actualiza su contabilidad (número de titulares).
    function _update(address from, address to, uint256 value) internal override {
        PropertyTokenStorage storage $ = _getStorage();
        IRentDistributor distributor = $.rentDistributor;
        if (address(distributor) != address(0)) distributor.updateAccounts(from, to);

        super._update(from, to, value);

        ICompliance c = $.compliance;
        if (from == address(0)) {
            c.created(to, value);
        } else if (to == address(0)) {
            c.destroyed(from, value);
        } else {
            c.transferred(from, to, value);
        }
    }

    function _getStorage() private pure returns (PropertyTokenStorage storage $) {
        assembly ("memory-safe") {
            $.slot := PROPERTY_TOKEN_STORAGE
        }
    }
}
