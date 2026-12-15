// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";
import {Script, console} from "forge-std/Script.sol";
import {Options} from "openzeppelin-foundry-upgrades/Options.sol";
import {Upgrades} from "openzeppelin-foundry-upgrades/Upgrades.sol";

/// @notice Prepara un upgrade para que la multisig lo proponga al timelock. NO actualiza nada por sí mismo.
/// @dev Pasos:
///      1. Valida la nueva implementación contra la actual (storage layout ERC-7201, inicializadores, etc.).
///         La nueva versión debe declarar `@custom:oz-upgrades-from <ContratoAnterior>` o usar REFERENCE_CONTRACT.
///      2. Despliega la nueva implementación (no cambia ningún proxy).
///      3. Imprime los datos de las dos transacciones que la Safe debe enviar al timelock:
///         `schedule` (ahora) y `execute` (cuando pase el retraso).
///
///      `forge script` solo compila el script y sus dependencias: hay que compilar ANTES el proyecto completo
///      para que exista el artefacto de la nueva implementación (y el build-info que usa el validador).
///
///        forge clean && FOUNDRY_PROFILE=upgrades forge build
///        FOUNDRY_PROFILE=upgrades forge script script/ProposeUpgrade.s.sol --rpc-url amoy --account deployer --broadcast --verify
///
///      Variables: PROXY_ADDRESS, TIMELOCK_ADDRESS, NEW_IMPLEMENTATION (p. ej. "PropertyTokenV2.sol"),
///                 UPGRADE_CALLDATA (opcional: llamada al reinitializer de la nueva versión, p. ej.
///                 `cast calldata "initializeV2(string,bytes32)" ...`), REFERENCE_CONTRACT (opcional),
///                 UPGRADE_SALT (opcional, bytes32).
contract ProposeUpgrade is Script {
    struct Proposal {
        address proxy;
        address timelock;
        address newImplementation;
        bytes upgradeCall;
        bytes32 salt;
        uint256 delay;
        bytes scheduleCalldata;
        bytes executeCalldata;
        bytes32 operationId;
    }

    function run() external returns (Proposal memory p) {
        p.proxy = vm.envAddress("PROXY_ADDRESS");
        p.timelock = vm.envAddress("TIMELOCK_ADDRESS");
        p.salt = vm.envOr("UPGRADE_SALT", bytes32(0));
        string memory newImplementation = vm.envString("NEW_IMPLEMENTATION");

        Options memory opts;
        opts.referenceContract = vm.envOr("REFERENCE_CONTRACT", string(""));

        vm.startBroadcast();
        p.newImplementation = Upgrades.prepareUpgrade(newImplementation, opts);
        vm.stopBroadcast();

        TimelockController timelock = TimelockController(payable(p.timelock));
        p.delay = timelock.getMinDelay();
        bytes memory initCall = vm.envOr("UPGRADE_CALLDATA", bytes(""));
        p.upgradeCall = abi.encodeCall(UUPSUpgradeable.upgradeToAndCall, (p.newImplementation, initCall));
        p.scheduleCalldata =
            abi.encodeCall(TimelockController.schedule, (p.proxy, 0, p.upgradeCall, bytes32(0), p.salt, p.delay));
        p.executeCalldata = abi.encodeCall(TimelockController.execute, (p.proxy, 0, p.upgradeCall, bytes32(0), p.salt));
        p.operationId = timelock.hashOperation(p.proxy, 0, p.upgradeCall, bytes32(0), p.salt);

        console.log("Nueva implementacion:", p.newImplementation);
        console.log("Retraso del timelock (s):", p.delay);
        console.log("Operation id:");
        console.logBytes32(p.operationId);
        console.log("--- Transaccion 1 (Safe -> timelock, ahora): to =", p.timelock, "value = 0, data =");
        console.logBytes(p.scheduleCalldata);
        console.log("--- Transaccion 2 (Safe -> timelock, tras el retraso): to =", p.timelock, "value = 0, data =");
        console.logBytes(p.executeCalldata);
    }
}
