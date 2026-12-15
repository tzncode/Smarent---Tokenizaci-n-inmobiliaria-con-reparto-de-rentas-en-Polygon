// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IIdentityRegistry
/// @notice Registro on-chain de inversores que han superado KYC/AML.
/// @dev Inspirado en el IdentityRegistry de ERC-3643. Simplificación: una wallet = un inversor,
///      y los datos de KYC (país y caducidad) se guardan directamente en lugar de usar ONCHAINID.
interface IIdentityRegistry {
    event IdentityRegistered(address indexed wallet, uint16 country, uint64 kycExpiresAt);
    event IdentityUpdated(address indexed wallet, uint16 country, uint64 kycExpiresAt);
    event IdentityRemoved(address indexed wallet);

    /// @notice `true` si la wallet está registrada y su KYC no ha caducado.
    function isVerified(address wallet) external view returns (bool);

    /// @notice `true` si la wallet está registrada (aunque el KYC haya caducado).
    function contains(address wallet) external view returns (bool);

    /// @notice País de residencia del inversor (ISO 3166-1 numérico, p. ej. 724 = España).
    function investorCountry(address wallet) external view returns (uint16);
}
