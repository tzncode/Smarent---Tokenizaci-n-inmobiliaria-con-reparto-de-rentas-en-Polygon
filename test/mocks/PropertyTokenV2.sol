// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PropertyToken} from "../../src/PropertyToken.sol";

/// @notice Versión 2 del token usada para probar upgrades: añade una referencia a los documentos legales
///         de la oferta (URI + hash), en su propio espacio de nombres ERC-7201 para no tocar el layout de la V1.
/// @dev Los inicializadores de los contratos padre ya se ejecutaron en el proxy con la V1 y NO deben repetirse;
///      el estado nuevo se inicializa con `initializeV2` (reinitializer). Por eso se permite `missing-initializer`.
/// @custom:oz-upgrades-from src/PropertyToken.sol:PropertyToken
/// @custom:oz-upgrades-unsafe-allow missing-initializer
contract PropertyTokenV2 is PropertyToken {
    /// @custom:storage-location erc7201:rwa.storage.PropertyTokenV2
    struct PropertyTokenV2Storage {
        string documentURI;
        bytes32 documentHash;
    }

    // keccak256(abi.encode(uint256(keccak256("rwa.storage.PropertyTokenV2")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant PROPERTY_TOKEN_V2_STORAGE =
        0x82c7a22057c49cf00b4559f67bf75b1c9adc8d976b52168f4d881aa95deb3700;

    event DocumentSet(string uri, bytes32 documentHash);

    /// @notice Inicializa el estado nuevo de la V2. Se ejecuta en la MISMA transacción que el upgrade
    ///         (`upgradeToAndCall(v2, abi.encodeCall(initializeV2, ...))`), así nadie puede adelantarse.
    /// @dev `reinitializer(2)`: solo una vez, y solo si la versión inicializada era < 2. Además exige admin
    ///      (en `upgradeToAndCall`, msg.sender es el timelock) por si alguien actualizara sin datos de init.
    function initializeV2(string calldata uri, bytes32 documentHash)
        external
        reinitializer(2)
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        _setDocument(uri, documentHash);
    }

    function setDocument(string calldata uri, bytes32 documentHash) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setDocument(uri, documentHash);
    }

    function _setDocument(string calldata uri, bytes32 documentHash) private {
        PropertyTokenV2Storage storage $ = _getV2Storage();
        $.documentURI = uri;
        $.documentHash = documentHash;
        emit DocumentSet(uri, documentHash);
    }

    function document() external view returns (string memory uri, bytes32 documentHash) {
        PropertyTokenV2Storage storage $ = _getV2Storage();
        return ($.documentURI, $.documentHash);
    }

    function version() external pure override returns (string memory) {
        return "2.0.0";
    }

    function _getV2Storage() private pure returns (PropertyTokenV2Storage storage $) {
        assembly ("memory-safe") {
            $.slot := PROPERTY_TOKEN_V2_STORAGE
        }
    }
}
