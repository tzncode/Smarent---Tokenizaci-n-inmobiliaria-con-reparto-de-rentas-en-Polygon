// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PropertyToken} from "../../src/PropertyToken.sol";

/// @notice Versión 2 INSEGURA a propósito: usa una variable `immutable` y una variable de estado lineal
///         inicializada en la declaración. Ninguna de las dos funciona detrás de un proxy (las immutables viven
///         en el bytecode de la implementación y los inicializadores en línea no se ejecutan en el proxy).
///         El plugin de OpenZeppelin debe rechazarla.
/// @custom:oz-upgrades-from src/PropertyToken.sol:PropertyToken
contract PropertyTokenV2Unsafe is PropertyToken {
    uint256 public immutable launchDate;
    uint256 public feeBps = 50;

    constructor() {
        launchDate = block.timestamp;
    }
}
