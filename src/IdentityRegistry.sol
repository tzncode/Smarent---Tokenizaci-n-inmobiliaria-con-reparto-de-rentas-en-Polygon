// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IIdentityRegistry} from "./interfaces/IIdentityRegistry.sol";
import {UpgradeableAccessControl} from "./utils/UpgradeableAccessControl.sol";

/// @title IdentityRegistry
/// @notice Lista blanca de inversores verificados. Solo una wallet registrada y con KYC vigente
///         puede recibir tokens de la propiedad o cobrar rentas.
/// @dev Actualizable (UUPS). Roles:
///      - DEFAULT_ADMIN_ROLE: TimelockController (gestiona roles con retraso).
///      - UPGRADER_ROLE: TimelockController.
///      - AGENT_ROLE: proveedor de KYC / agente de transferencias; alta, baja y modificación de inversores.
///      - GUARDIAN_ROLE: multisig; puede retirar de inmediato el rol a un agente comprometido.
///      No se guarda ningún dato personal on-chain: solo país (código numérico) y fecha de caducidad del KYC.
contract IdentityRegistry is IIdentityRegistry, UpgradeableAccessControl {
    bytes32 public constant AGENT_ROLE = keccak256("AGENT_ROLE");
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");

    struct Identity {
        uint16 country; // ISO 3166-1 numérico
        uint64 kycExpiresAt; // timestamp unix
        bool registered;
    }

    /// @custom:storage-location erc7201:rwa.storage.IdentityRegistry
    struct IdentityRegistryStorage {
        mapping(address wallet => Identity) identities;
    }

    // keccak256(abi.encode(uint256(keccak256("rwa.storage.IdentityRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant IDENTITY_REGISTRY_STORAGE =
        0xcc53311f698aba1270f4abe94b71d64cb4434400d5987e5d3ca2e539ac6e7e00;

    event AgentRevokedByGuardian(address indexed agent, address indexed guardian);

    error AlreadyRegistered(address wallet);
    error NotRegistered(address wallet);
    error InvalidCountry(uint16 country);
    error InvalidKycExpiry(uint64 kycExpiresAt);
    error LengthMismatch();

    function initialize(address admin) external initializer {
        __UpgradeableAccessControl_init(admin);
    }

    /// @inheritdoc UpgradeableAccessControl
    function version() external pure virtual override returns (string memory) {
        return "1.0.0";
    }

    // ------------------------------------------------------------------
    // Gestión de identidades (AGENT_ROLE)
    // ------------------------------------------------------------------

    function registerIdentity(address wallet, uint16 country, uint64 kycExpiresAt) external onlyRole(AGENT_ROLE) {
        _register(wallet, country, kycExpiresAt);
    }

    function batchRegisterIdentity(
        address[] calldata wallets,
        uint16[] calldata countries,
        uint64[] calldata kycExpiries
    ) external onlyRole(AGENT_ROLE) {
        uint256 len = wallets.length;
        if (len != countries.length || len != kycExpiries.length) revert LengthMismatch();
        for (uint256 i; i < len; ++i) {
            _register(wallets[i], countries[i], kycExpiries[i]);
        }
    }

    /// @notice Actualiza país y/o caducidad del KYC (p. ej. renovación anual).
    function updateIdentity(address wallet, uint16 country, uint64 kycExpiresAt) external onlyRole(AGENT_ROLE) {
        IdentityRegistryStorage storage $ = _getStorage();
        if (!$.identities[wallet].registered) revert NotRegistered(wallet);
        _validate(country, kycExpiresAt);
        $.identities[wallet] = Identity({country: country, kycExpiresAt: kycExpiresAt, registered: true});
        emit IdentityUpdated(wallet, country, kycExpiresAt);
    }

    /// @notice Da de baja una wallet. Sus tokens quedan bloqueados (no puede recibir ni cobrar)
    ///         hasta que un agente los mueva con `forcedTransfer` o `recoveryAddress`.
    function removeIdentity(address wallet) external onlyRole(AGENT_ROLE) {
        IdentityRegistryStorage storage $ = _getStorage();
        if (!$.identities[wallet].registered) revert NotRegistered(wallet);
        delete $.identities[wallet];
        emit IdentityRemoved(wallet);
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

    /// @inheritdoc IIdentityRegistry
    function isVerified(address wallet) external view returns (bool) {
        Identity memory id = _getStorage().identities[wallet];
        // forge-lint: disable-next-line(block-timestamp) — plazos de días; unos segundos de desviación no importan.
        return id.registered && id.kycExpiresAt > block.timestamp;
    }

    /// @inheritdoc IIdentityRegistry
    function contains(address wallet) external view returns (bool) {
        return _getStorage().identities[wallet].registered;
    }

    /// @inheritdoc IIdentityRegistry
    function investorCountry(address wallet) external view returns (uint16) {
        return _getStorage().identities[wallet].country;
    }

    function identity(address wallet) external view returns (Identity memory) {
        return _getStorage().identities[wallet];
    }

    // ------------------------------------------------------------------
    // Internas
    // ------------------------------------------------------------------

    function _register(address wallet, uint16 country, uint64 kycExpiresAt) private {
        if (wallet == address(0)) revert ZeroAddress();
        IdentityRegistryStorage storage $ = _getStorage();
        if ($.identities[wallet].registered) revert AlreadyRegistered(wallet);
        _validate(country, kycExpiresAt);
        $.identities[wallet] = Identity({country: country, kycExpiresAt: kycExpiresAt, registered: true});
        emit IdentityRegistered(wallet, country, kycExpiresAt);
    }

    function _validate(uint16 country, uint64 kycExpiresAt) private view {
        // ISO 3166-1 numérico: 001..999
        if (country == 0 || country > 999) revert InvalidCountry(country);
        // forge-lint: disable-next-line(block-timestamp) — plazos de días; unos segundos de desviación no importan.
        if (kycExpiresAt <= block.timestamp) revert InvalidKycExpiry(kycExpiresAt);
    }

    function _getStorage() private pure returns (IdentityRegistryStorage storage $) {
        assembly ("memory-safe") {
            $.slot := IDENTITY_REGISTRY_STORAGE
        }
    }
}
