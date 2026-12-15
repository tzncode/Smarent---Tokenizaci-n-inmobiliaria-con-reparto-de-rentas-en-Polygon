// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IRentDistributor
/// @notice Parte del distribuidor de rentas que necesita conocer el token.
interface IRentDistributor {
    /// @notice Token de propiedad al que está ligado el distribuidor.
    function token() external view returns (address);

    /// @notice Liquida las rentas pendientes de dos cuentas ANTES de que cambien sus balances.
    /// @dev Solo puede llamarlo el token, desde su `_update`.
    function updateAccounts(address a, address b) external;

    /// @notice Traspasa las rentas acumuladas de una wallet perdida a la nueva wallet del inversor.
    /// @dev Solo puede llamarlo el token, desde `recoveryAddress`.
    function migrateAccount(address from, address to) external;
}
