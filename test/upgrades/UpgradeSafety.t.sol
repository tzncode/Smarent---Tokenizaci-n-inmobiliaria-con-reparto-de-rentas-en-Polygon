// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ProposeUpgrade} from "../../script/ProposeUpgrade.s.sol";
import {BaseTest} from "../BaseTest.sol";
import {PropertyTokenV2} from "../mocks/PropertyTokenV2.sol";
import {Options} from "openzeppelin-foundry-upgrades/Options.sol";
import {Upgrades} from "openzeppelin-foundry-upgrades/Upgrades.sol";

/// @notice Validaciones de seguridad de upgrades con el plugin oficial de OpenZeppelin (paquete upgrades-core):
///         constructores, `immutable`, inicializadores en línea,
///         `delegatecall`/`selfdestruct` y compatibilidad del storage layout entre versiones.
/// @dev Requiere `forge clean && FOUNDRY_PROFILE=upgrades forge test`.
///      Las funciones del plugin son `internal`: para comprobar que revierten se envuelven en llamadas externas.
contract UpgradeSafetyTest is BaseTest {
    function validateImplementation(string memory name) external {
        Options memory opts;
        Upgrades.validateImplementation(name, opts);
    }

    function validateUpgrade(string memory name) external {
        Options memory opts;
        Upgrades.validateUpgrade(name, opts);
    }

    function test_CurrentImplementationsAreUpgradeSafe() public {
        this.validateImplementation("IdentityRegistry.sol");
        this.validateImplementation("PropertyCompliance.sol");
        this.validateImplementation("PropertyToken.sol");
    }

    function test_V2IsStorageCompatibleWithV1() public {
        this.validateUpgrade("PropertyTokenV2.sol");
    }

    /// @dev No basta con `vm.expectRevert()` genérico: también pasaría si fallara npm o el compilador.
    ///      Se exige que el motivo sea exactamente el problema de seguridad que se quiere detectar.
    function test_RevertWhen_V2UsesImmutablesOrInlineInitializers() public {
        try this.validateUpgrade("PropertyTokenV2Unsafe.sol") {
            fail();
        } catch Error(string memory reason) {
            assertTrue(vm.contains(reason, "Variable `launchDate` is immutable"), reason);
            assertTrue(vm.contains(reason, "Variable `feeBps` is assigned an initial value"), reason);
            assertTrue(vm.contains(reason, "has a constructor"), reason);
        }
    }

    /// @dev Flujo de producción completo: el script valida y despliega la V2, la multisig envía al timelock
    ///      los datos que imprime el script (schedule), espera el retraso y ejecuta.
    function test_ProposeUpgradeScriptEndToEnd() public {
        _register(alice);
        _mint(alice, 100);

        vm.setEnv("PROXY_ADDRESS", vm.toString(address(token)));
        vm.setEnv("TIMELOCK_ADDRESS", vm.toString(address(timelock)));
        vm.setEnv("NEW_IMPLEMENTATION", "PropertyTokenV2.sol");
        vm.setEnv(
            "UPGRADE_CALLDATA",
            vm.toString(abi.encodeCall(PropertyTokenV2.initializeV2, ("ipfs://prospecto-v1", keccak256("pdf"))))
        );
        ProposeUpgrade.Proposal memory p = new ProposeUpgrade().run();

        assertEq(p.delay, TIMELOCK_DELAY);
        assertFalse(timelock.isOperation(p.operationId));

        vm.prank(multisig);
        (bool ok,) = address(timelock).call(p.scheduleCalldata);
        assertTrue(ok, "schedule");
        assertTrue(timelock.isOperationPending(p.operationId));

        vm.warp(vm.getBlockTimestamp() + p.delay);
        vm.prank(multisig);
        (ok,) = address(timelock).call(p.executeCalldata);
        assertTrue(ok, "execute");

        assertEq(token.version(), "2.0.0");
        assertEq(token.balanceOf(alice), 100);
        (string memory uri, bytes32 docHash) = PropertyTokenV2(address(token)).document();
        assertEq(uri, "ipfs://prospecto-v1", "el reinitializer se ejecuto en la misma transaccion");
        assertEq(docHash, keccak256("pdf"));
    }
}
