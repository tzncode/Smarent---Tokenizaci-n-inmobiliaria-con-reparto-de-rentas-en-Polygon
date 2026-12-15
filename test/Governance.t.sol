// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IdentityRegistry} from "../src/IdentityRegistry.sol";
import {PropertyCompliance} from "../src/PropertyCompliance.sol";
import {PropertyToken} from "../src/PropertyToken.sol";
import {RentDistributor} from "../src/RentDistributor.sol";
import {BaseTest} from "./BaseTest.sol";
import {PropertyTokenV2} from "./mocks/PropertyTokenV2.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @notice Seguridad del patrón UUPS, del timelock y del guardián.
contract GovernanceTest is BaseTest {
    bytes32 internal constant PROPOSER_ROLE = keccak256("PROPOSER_ROLE");
    bytes32 internal constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");

    address internal v2Impl;

    function setUp() public override {
        super.setUp();
        v2Impl = address(new PropertyTokenV2());
        _register(alice);
        _register(bob);
        _register(carol);
        _mint(alice, 600);
        _mint(bob, 400);
    }

    function _upgradeCall(address impl, bytes memory init) internal pure returns (bytes memory) {
        return abi.encodeCall(UUPSUpgradeable.upgradeToAndCall, (impl, init));
    }

    function _implementationOf(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.IMPLEMENTATION_SLOT))));
    }

    // ------------------------------------------------------------------
    // Inicialización
    // ------------------------------------------------------------------

    /// @dev Contra el ataque de "implementación sin inicializar" (SCSVS S1.2.A6 / S1.2.C4).
    function test_ImplementationsCannotBeInitialized() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        IdentityRegistry(deployment.registryImplementation).initialize(eve);

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        PropertyCompliance(deployment.complianceImplementation).initialize(eve, 0, 0, 0);

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        PropertyToken(deployment.tokenImplementation).initialize("X", "X", 0, eve, registry, compliance);
    }

    function test_ProxiesCannotBeReinitialized() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        registry.initialize(eve);
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        compliance.initialize(eve, 0, 0, 0);
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        token.initialize("X", "X", 0, eve, registry, compliance);
    }

    function test_RevertWhen_UpgradeCalledOnImplementationDirectly() public {
        vm.expectRevert(UUPSUpgradeable.UUPSUnauthorizedCallContext.selector);
        PropertyToken(deployment.tokenImplementation).upgradeToAndCall(v2Impl, "");
    }

    /// @dev Todo el estado vive en espacios de nombres ERC-7201: los slots lineales del proxy están vacíos,
    ///      de modo que añadir variables en versiones futuras no puede pisar datos existentes.
    function test_ProxyStorageIsNamespaced() public view {
        for (uint256 i; i < 50; ++i) {
            assertEq(vm.load(address(token), bytes32(i)), bytes32(0));
            assertEq(vm.load(address(registry), bytes32(i)), bytes32(0));
            assertEq(vm.load(address(compliance), bytes32(i)), bytes32(0));
        }
        assertEq(_implementationOf(address(token)), deployment.tokenImplementation);
    }

    function test_VersionsAreExposed() public view {
        assertEq(token.version(), "1.0.0");
        assertEq(registry.version(), "1.0.0");
        assertEq(compliance.version(), "1.0.0");
    }

    // ------------------------------------------------------------------
    // Quién puede actualizar
    // ------------------------------------------------------------------

    function testFuzz_OnlyTimelockCanUpgrade(address caller) public {
        vm.assume(caller != address(timelock));
        bytes memory err =
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, caller, UPGRADER_ROLE);

        vm.startPrank(caller);
        vm.expectRevert(err);
        token.upgradeToAndCall(v2Impl, "");
        vm.expectRevert(err);
        registry.upgradeToAndCall(deployment.registryImplementation, "");
        vm.expectRevert(err);
        compliance.upgradeToAndCall(deployment.complianceImplementation, "");
        vm.stopPrank();
    }

    function test_RevertWhen_MultisigGrantsRolesDirectly() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, multisig, DEFAULT_ADMIN_ROLE
            )
        );
        vm.prank(multisig);
        token.grantRole(UPGRADER_ROLE, multisig);
    }

    // ------------------------------------------------------------------
    // Upgrade a través del timelock
    // ------------------------------------------------------------------

    function test_UpgradeThroughTimelockPreservesStateAndAccounting() public {
        _depositRent(1000 * ONE_USDC);
        vm.startPrank(agent);
        token.freezePartialTokens(alice, 100);
        token.setAddressFrozen(carol, true);
        vm.stopPrank();
        uint256 holdersBefore = compliance.holderCount();

        bytes memory init = abi.encodeCall(PropertyTokenV2.initializeV2, ("ipfs://prospecto", keccak256("doc")));
        _governance(address(token), _upgradeCall(v2Impl, init));

        // Lógica nueva activa e inicializada en la misma transacción
        assertEq(token.version(), "2.0.0");
        assertEq(_implementationOf(address(token)), v2Impl);
        (string memory uri, bytes32 docHash) = PropertyTokenV2(address(token)).document();
        assertEq(uri, "ipfs://prospecto");
        assertEq(docHash, keccak256("doc"));

        // Estado conservado
        assertEq(token.name(), "Inmueble Calle Mayor 1");
        assertEq(token.balanceOf(alice), 600);
        assertEq(token.totalSupply(), 1000);
        assertEq(token.getFrozenTokens(alice), 100);
        assertTrue(token.isFrozen(carol));
        assertEq(compliance.holderCount(), holdersBefore);
        assertTrue(token.hasRole(AGENT_ROLE, agent));
        assertEq(distributor.claimable(alice), 600 * ONE_USDC);

        // Los hooks siguen funcionando: el reparto posterior al upgrade es correcto
        vm.prank(alice);
        token.transfer(bob, 300);
        _depositRent(1000 * ONE_USDC);
        assertEq(distributor.claimable(alice), 900 * ONE_USDC);
        assertEq(distributor.claimable(bob), 1100 * ONE_USDC);
    }

    function test_RevertWhen_ReinitializerCalledAgain() public {
        bytes memory init = abi.encodeCall(PropertyTokenV2.initializeV2, ("ipfs://a", bytes32(0)));
        _governance(address(token), _upgradeCall(v2Impl, init));

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        vm.prank(admin);
        PropertyTokenV2(address(token)).initializeV2("ipfs://b", bytes32(0));
    }

    /// @dev Defensa en profundidad: si se actualizara sin datos de init, nadie salvo el admin podría
    ///      ejecutar el reinitializer después.
    function test_RevertWhen_AttackerCallsReinitializerAfterUpgradeWithoutInit() public {
        _governance(address(token), _upgradeCall(v2Impl, ""));
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, eve, DEFAULT_ADMIN_ROLE)
        );
        vm.prank(eve);
        PropertyTokenV2(address(token)).initializeV2("ipfs://malicioso", bytes32(0));
    }

    function test_RevertWhen_UpgradeToNonUupsImplementation() public {
        bytes memory data = _upgradeCall(address(usdc), "");
        bytes32 salt = keccak256("non-uups");
        _schedule(address(token), data, salt);
        vm.warp(vm.getBlockTimestamp() + TIMELOCK_DELAY);
        vm.expectRevert(abi.encodeWithSelector(ERC1967Utils.ERC1967InvalidImplementation.selector, address(usdc)));
        _execute(address(token), data, salt);
        assertEq(token.version(), "1.0.0", "el proxy no queda inutilizado");
    }

    function testFuzz_ExecuteRevertsUntilDelayElapses(uint256 wait) public {
        wait = bound(wait, 0, TIMELOCK_DELAY - 1);
        bytes memory data = _upgradeCall(v2Impl, "");
        bytes32 salt = keccak256("delay");
        _schedule(address(token), data, salt);
        bytes32 id = timelock.hashOperation(address(token), 0, data, bytes32(0), salt);

        vm.warp(vm.getBlockTimestamp() + wait);
        vm.expectRevert(
            abi.encodeWithSelector(
                TimelockController.TimelockUnexpectedOperationState.selector,
                id,
                bytes32(1 << uint8(TimelockController.OperationState.Ready))
            )
        );
        _execute(address(token), data, salt);

        vm.warp(vm.getBlockTimestamp() + (TIMELOCK_DELAY - wait));
        _execute(address(token), data, salt);
        assertEq(token.version(), "2.0.0");
    }

    function test_RevertWhen_ScheduleBelowMinimumDelay() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                TimelockController.TimelockInsufficientDelay.selector, TIMELOCK_DELAY - 1, TIMELOCK_DELAY
            )
        );
        vm.prank(multisig);
        timelock.schedule(address(token), 0, _upgradeCall(v2Impl, ""), bytes32(0), bytes32(0), TIMELOCK_DELAY - 1);
    }

    function testFuzz_RevertWhen_NonProposerSchedules(address caller) public {
        vm.assume(caller != multisig);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, caller, PROPOSER_ROLE)
        );
        vm.prank(caller);
        timelock.schedule(address(token), 0, _upgradeCall(v2Impl, ""), bytes32(0), bytes32(0), TIMELOCK_DELAY);
    }

    function test_RevertWhen_NonExecutorExecutes() public {
        bytes memory data = _upgradeCall(v2Impl, "");
        _schedule(address(token), data, bytes32(0));
        vm.warp(vm.getBlockTimestamp() + TIMELOCK_DELAY);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, agent, EXECUTOR_ROLE)
        );
        vm.prank(agent);
        timelock.execute(address(token), 0, data, bytes32(0), bytes32(0));
    }

    function test_MultisigCanCancelPendingUpgrade() public {
        bytes memory data = _upgradeCall(v2Impl, "");
        _schedule(address(token), data, bytes32(0));
        bytes32 id = timelock.hashOperation(address(token), 0, data, bytes32(0), bytes32(0));

        vm.prank(multisig);
        timelock.cancel(id);
        assertFalse(timelock.isOperation(id));

        vm.warp(vm.getBlockTimestamp() + TIMELOCK_DELAY);
        vm.expectRevert(
            abi.encodeWithSelector(
                TimelockController.TimelockUnexpectedOperationState.selector,
                id,
                bytes32(1 << uint8(TimelockController.OperationState.Ready))
            )
        );
        _execute(address(token), data, bytes32(0));
        assertEq(token.version(), "1.0.0");
    }

    function test_TimelockDelayCanOnlyChangeThroughTimelock() public {
        vm.expectRevert(abi.encodeWithSelector(TimelockController.TimelockUnauthorizedCaller.selector, multisig));
        vm.prank(multisig);
        timelock.updateDelay(0);

        _governance(address(timelock), abi.encodeCall(TimelockController.updateDelay, (7 days)));
        assertEq(timelock.getMinDelay(), 7 days);
    }

    function test_RoleAndRuleChangesGoThroughTimelock() public {
        address newAgent = makeAddr("newAgent");
        _governance(address(token), abi.encodeCall(IAccessControl.grantRole, (AGENT_ROLE, newAgent)));
        assertTrue(token.hasRole(AGENT_ROLE, newAgent));

        _governance(address(compliance), abi.encodeCall(PropertyCompliance.setMaxHolders, (25)));
        assertEq(compliance.maxHolders(), 25);
    }

    function test_UpgradeRegistryAndComplianceKeepState() public {
        vm.prank(admin);
        compliance.setCountryBlocked(NORTH_KOREA, true);
        address newRegistryImpl = address(new IdentityRegistry());
        address newComplianceImpl = address(new PropertyCompliance());

        _governance(address(registry), _upgradeCall(newRegistryImpl, ""));
        _governance(address(compliance), _upgradeCall(newComplianceImpl, ""));

        assertEq(_implementationOf(address(registry)), newRegistryImpl);
        assertEq(_implementationOf(address(compliance)), newComplianceImpl);
        assertTrue(registry.contains(alice));
        assertEq(compliance.holderCount(), 2);
        assertTrue(compliance.isCountryBlocked(NORTH_KOREA));
    }

    // ------------------------------------------------------------------
    // Guardián (multisig, sin retraso)
    // ------------------------------------------------------------------

    function test_GuardianPausesAndUnpausesTokenWithoutDelay() public {
        vm.prank(multisig);
        token.pause();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vm.prank(alice);
        token.transfer(bob, 1);

        vm.prank(multisig);
        token.unpause();
        vm.prank(alice);
        token.transfer(bob, 1);
    }

    function test_RevertWhen_UnauthorizedAccountPausesToken() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.UnauthorizedPauser.selector, eve));
        vm.prank(eve);
        token.pause();
    }

    function test_GuardianRevokesCompromisedAgent() public {
        vm.startPrank(multisig);
        token.emergencyRevokeAgent(agent);
        registry.emergencyRevokeAgent(agent);
        vm.stopPrank();

        assertFalse(token.hasRole(AGENT_ROLE, agent));
        assertFalse(registry.hasRole(AGENT_ROLE, agent));

        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, agent, AGENT_ROLE)
        );
        vm.prank(agent);
        token.mint(agent, 1_000_000);
    }

    function test_RevertWhen_NonGuardianUsesEmergencyRevoke() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, agent, GUARDIAN_ROLE)
        );
        vm.prank(agent);
        token.emergencyRevokeAgent(agent);
    }

    function test_GuardianPausesDistributorWithoutBlockingTransfers() public {
        _depositRent(1000 * ONE_USDC);
        vm.prank(multisig);
        distributor.pause();

        vm.expectRevert(Pausable.EnforcedPause.selector);
        vm.prank(alice);
        distributor.claim();

        usdc.mint(depositor, 1);
        vm.startPrank(depositor);
        usdc.approve(address(distributor), 1);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        distributor.depositRent(1);
        vm.stopPrank();

        // Los hooks del token no se pausan: las transferencias siguen y la contabilidad sigue cuadrando.
        vm.prank(alice);
        token.transfer(carol, 600);

        vm.prank(multisig);
        distributor.unpause();
        vm.prank(alice);
        assertEq(distributor.claim(), 600 * ONE_USDC);
        assertEq(distributor.claimable(carol), 0);
    }

    function test_RevertWhen_NonGuardianPausesDistributor() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, admin, GUARDIAN_ROLE)
        );
        vm.prank(admin);
        RentDistributor(address(distributor)).pause();
    }
}
