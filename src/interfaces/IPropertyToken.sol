// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IIdentityRegistry} from "./IIdentityRegistry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title IPropertyToken
/// @notice Lo que el compliance y el distribuidor necesitan leer del token de propiedad.
interface IPropertyToken is IERC20 {
    function identityRegistry() external view returns (IIdentityRegistry);

    function isFrozen(address wallet) external view returns (bool);

    function getFrozenTokens(address wallet) external view returns (uint256);
}
