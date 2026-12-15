// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ICompliance} from "./interfaces/ICompliance.sol";
import {IPropertyToken} from "./interfaces/IPropertyToken.sol";
import {UpgradeableAccessControl} from "./utils/UpgradeableAccessControl.sol";

/// @title PropertyCompliance
/// @notice Reglas de la oferta que se comprueban en cada emisión y transferencia:
///         - Número máximo de titulares (límites habituales en ofertas privadas).
///         - Balance máximo por inversor (evita concentración).
///         - Periodo de lock-up: hasta esa fecha solo se permite emitir, no transferir entre inversores.
///         - Países bloqueados (sanciones, jurisdicciones no autorizadas).
/// @dev Actualizable (UUPS). Los cambios de reglas los hace DEFAULT_ADMIN_ROLE (TimelockController), de modo
///      que los inversores ven cualquier cambio antes de que entre en vigor.
///      El token llama a los hooks `created` / `transferred` / `destroyed` DESPUÉS de mover balances,
///      lo que permite llevar la cuenta de titulares sin iterar sobre todos los inversores.
///      Un valor 0 en `maxHolders` o `maxBalancePerInvestor` significa "sin límite".
contract PropertyCompliance is ICompliance, UpgradeableAccessControl {
    // Códigos de restricción (estilo ERC-1404)
    uint8 public constant SUCCESS = 0;
    uint8 public constant LOCKUP_ACTIVE = 1;
    uint8 public constant COUNTRY_BLOCKED = 2;
    uint8 public constant MAX_BALANCE_EXCEEDED = 3;
    uint8 public constant MAX_HOLDERS_EXCEEDED = 4;

    /// @custom:storage-location erc7201:rwa.storage.PropertyCompliance
    struct PropertyComplianceStorage {
        address token;
        uint64 lockupEndsAt;
        uint256 maxHolders;
        uint256 maxBalancePerInvestor;
        uint256 holderCount;
        mapping(uint16 country => bool blocked) blockedCountries;
    }

    // keccak256(abi.encode(uint256(keccak256("rwa.storage.PropertyCompliance")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant PROPERTY_COMPLIANCE_STORAGE =
        0x94f9e81a573f73887da80612853d823fcb696fcce26b26d5760efa7e0737db00;

    event MaxHoldersSet(uint256 maxHolders);
    event MaxBalancePerInvestorSet(uint256 maxBalance);
    event LockupEndsAtSet(uint64 lockupEndsAt);
    event CountryBlockedSet(uint16 indexed country, bool blocked);

    error TokenAlreadyBound();
    error TokenHasSupply();
    error OnlyToken();

    modifier onlyToken() {
        if (msg.sender != _getStorage().token) revert OnlyToken();
        _;
    }

    function initialize(address admin, uint256 maxHolders_, uint256 maxBalancePerInvestor_, uint64 lockupEndsAt_)
        external
        initializer
    {
        __UpgradeableAccessControl_init(admin);
        PropertyComplianceStorage storage $ = _getStorage();
        $.maxHolders = maxHolders_;
        $.maxBalancePerInvestor = maxBalancePerInvestor_;
        $.lockupEndsAt = lockupEndsAt_;
        emit MaxHoldersSet(maxHolders_);
        emit MaxBalancePerInvestorSet(maxBalancePerInvestor_);
        emit LockupEndsAtSet(lockupEndsAt_);
    }

    /// @inheritdoc UpgradeableAccessControl
    function version() external pure virtual override returns (string memory) {
        return "1.0.0";
    }

    // ------------------------------------------------------------------
    // Vinculación con el token
    // ------------------------------------------------------------------

    /// @inheritdoc ICompliance
    /// @dev Solo una vez y con supply 0: si se vinculara con tokens ya emitidos, `holderCount` sería incorrecto.
    function bindToken(address token_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (token_ == address(0)) revert ZeroAddress();
        PropertyComplianceStorage storage $ = _getStorage();
        if ($.token != address(0)) revert TokenAlreadyBound();
        if (IPropertyToken(token_).totalSupply() != 0) revert TokenHasSupply();
        $.token = token_;
        emit TokenBound(token_);
    }

    // ------------------------------------------------------------------
    // Configuración (DEFAULT_ADMIN_ROLE = timelock)
    // ------------------------------------------------------------------

    function setMaxHolders(uint256 maxHolders_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _getStorage().maxHolders = maxHolders_;
        emit MaxHoldersSet(maxHolders_);
    }

    function setMaxBalancePerInvestor(uint256 maxBalance_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _getStorage().maxBalancePerInvestor = maxBalance_;
        emit MaxBalancePerInvestorSet(maxBalance_);
    }

    function setLockupEndsAt(uint64 lockupEndsAt_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _getStorage().lockupEndsAt = lockupEndsAt_;
        emit LockupEndsAtSet(lockupEndsAt_);
    }

    function setCountryBlocked(uint16 country, bool blocked) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _getStorage().blockedCountries[country] = blocked;
        emit CountryBlockedSet(country, blocked);
    }

    // ------------------------------------------------------------------
    // Lectura
    // ------------------------------------------------------------------

    /// @inheritdoc ICompliance
    function token() external view returns (address) {
        return _getStorage().token;
    }

    function maxHolders() external view returns (uint256) {
        return _getStorage().maxHolders;
    }

    function maxBalancePerInvestor() external view returns (uint256) {
        return _getStorage().maxBalancePerInvestor;
    }

    function lockupEndsAt() external view returns (uint64) {
        return _getStorage().lockupEndsAt;
    }

    function holderCount() external view returns (uint256) {
        return _getStorage().holderCount;
    }

    function isCountryBlocked(uint16 country) external view returns (bool) {
        return _getStorage().blockedCountries[country];
    }

    // ------------------------------------------------------------------
    // Reglas
    // ------------------------------------------------------------------

    /// @inheritdoc ICompliance
    function detectTransferRestriction(address from, address to, uint256 amount) public view returns (uint8) {
        // Una transferencia de 0 o a uno mismo no cambia titulares ni concentración.
        if (amount == 0 || from == to) return SUCCESS;

        PropertyComplianceStorage storage $ = _getStorage();
        bool isMint = from == address(0);
        // forge-lint: disable-next-line(block-timestamp) — plazos de días; unos segundos de desviación no importan.
        if (!isMint && block.timestamp < $.lockupEndsAt) return LOCKUP_ACTIVE;

        IPropertyToken t = IPropertyToken($.token);
        if ($.blockedCountries[t.identityRegistry().investorCountry(to)]) return COUNTRY_BLOCKED;

        uint256 toBalance = t.balanceOf(to);
        uint256 maxBalance = $.maxBalancePerInvestor;
        if (maxBalance != 0 && toBalance + amount > maxBalance) return MAX_BALANCE_EXCEEDED;

        uint256 maxH = $.maxHolders;
        if (maxH != 0 && toBalance == 0) {
            // Si el emisor transfiere todo su balance deja de ser titular y libera su plaza.
            // forge-lint: disable-next-line(incorrect-strict-equality) — igualdad exacta intencionada (ver @dev del contrato).
            bool senderExits = !isMint && t.balanceOf(from) == amount;
            if (!senderExits && $.holderCount >= maxH) return MAX_HOLDERS_EXCEEDED;
        }

        return SUCCESS;
    }

    /// @inheritdoc ICompliance
    function canTransfer(address from, address to, uint256 amount) external view returns (bool) {
        return detectTransferRestriction(from, to, amount) == SUCCESS;
    }

    // ------------------------------------------------------------------
    // Hooks (solo el token)
    // ------------------------------------------------------------------

    /// @inheritdoc ICompliance
    function transferred(address from, address to, uint256 amount) external onlyToken {
        if (amount == 0 || from == to) return;
        _afterSend(from);
        _afterReceive(to, amount);
    }

    /// @inheritdoc ICompliance
    function created(address to, uint256 amount) external onlyToken {
        if (amount == 0) return;
        _afterReceive(to, amount);
    }

    /// @inheritdoc ICompliance
    function destroyed(address from, uint256 amount) external onlyToken {
        if (amount == 0) return;
        _afterSend(from);
    }

    /// @dev Tras recibir: si su balance es exactamente lo recibido, antes tenía 0 → nuevo titular.
    function _afterReceive(address to, uint256 amount) private {
        PropertyComplianceStorage storage $ = _getStorage();
        // forge-lint: disable-next-line(incorrect-strict-equality) — igualdad exacta intencionada (ver @dev del contrato).
        if (IPropertyToken($.token).balanceOf(to) == amount) ++$.holderCount;
    }

    /// @dev Tras enviar: si su balance quedó a 0, deja de ser titular.
    function _afterSend(address from) private {
        PropertyComplianceStorage storage $ = _getStorage();
        // forge-lint: disable-next-line(incorrect-strict-equality) — igualdad exacta intencionada (ver @dev del contrato).
        if (IPropertyToken($.token).balanceOf(from) == 0) --$.holderCount;
    }

    function _getStorage() private pure returns (PropertyComplianceStorage storage $) {
        assembly ("memory-safe") {
            $.slot := PROPERTY_COMPLIANCE_STORAGE
        }
    }
}
