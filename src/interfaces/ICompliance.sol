// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ICompliance
/// @notice Reglas de cumplimiento que se evalúan antes de cada transferencia del token.
/// @dev Los nombres de los hooks (`transferred`, `created`, `destroyed`) siguen ERC-3643.
///      `detectTransferRestriction` sigue la idea de ERC-1404: devuelve un código en vez de un bool
///      para poder explicar por qué se rechaza una transferencia.
interface ICompliance {
    event TokenBound(address indexed token);

    /// @notice Vincula el token. Solo puede hacerse una vez y con supply 0.
    function bindToken(address token_) external;

    /// @notice Token vinculado a este módulo de compliance.
    function token() external view returns (address);

    /// @notice Código de restricción (0 = permitido). `from == address(0)` indica emisión (mint).
    function detectTransferRestriction(address from, address to, uint256 amount) external view returns (uint8);

    /// @notice `true` si la transferencia cumple todas las reglas.
    function canTransfer(address from, address to, uint256 amount) external view returns (bool);

    /// @notice Hook llamado por el token DESPUÉS de una transferencia entre inversores.
    function transferred(address from, address to, uint256 amount) external;

    /// @notice Hook llamado por el token DESPUÉS de emitir tokens.
    function created(address to, uint256 amount) external;

    /// @notice Hook llamado por el token DESPUÉS de quemar tokens.
    function destroyed(address from, uint256 amount) external;
}
