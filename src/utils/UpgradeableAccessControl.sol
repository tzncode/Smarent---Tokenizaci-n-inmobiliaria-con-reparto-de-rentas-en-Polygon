// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";

/// @title UpgradeableAccessControl
/// @notice Base común de los contratos actualizables del sistema (patrón UUPS, ERC-1822 / ERC-1967).
/// @dev Seguridad del patrón:
///      - El constructor llama a `_disableInitializers()`: nadie puede inicializar (ni tomar el control de)
///        el contrato de implementación. Solo los proxies se inicializan.
///      - La lógica de upgrade vive en la implementación (UUPS) y está protegida por `UPGRADER_ROLE`, que en
///        producción solo tiene el TimelockController (controlado por la multisig, con retraso obligatorio).
///      - No hay variables de estado lineales ni `immutable`: cada contrato guarda su estado en un struct con
///        espacio de nombres ERC-7201, para que añadir variables en versiones futuras no corrompa datos.
abstract contract UpgradeableAccessControl is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    /// @notice Puede actualizar la implementación. En producción: solo el TimelockController.
    bytes32 public constant UPGRADER_ROLE = keccak256("UPGRADER_ROLE");

    error ZeroAddress();

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @dev Concede DEFAULT_ADMIN_ROLE a `admin`. Debe llamarse desde el `initialize` del contrato hijo.
    // forge-lint: disable-next-line(mixed-case-function) — convención de OpenZeppelin para inicializadores.
    function __UpgradeableAccessControl_init(address admin) internal onlyInitializing {
        if (admin == address(0)) revert ZeroAddress();
        __AccessControl_init();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    /// @notice Versión de la implementación, para comprobar on-chain qué lógica está activa.
    function version() external pure virtual returns (string memory);

    /// @dev Solo UPGRADER_ROLE puede cambiar la implementación. `upgradeToAndCall` verifica además que la
    ///      nueva implementación sea UUPS (`proxiableUUID`), lo que evita "brickear" el proxy.
    function _authorizeUpgrade(address) internal virtual override onlyRole(UPGRADER_ROLE) {}
}
