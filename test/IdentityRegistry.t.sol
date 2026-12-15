// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IdentityRegistry} from "../src/IdentityRegistry.sol";
import {IIdentityRegistry} from "../src/interfaces/IIdentityRegistry.sol";
import {UpgradeableAccessControl} from "../src/utils/UpgradeableAccessControl.sol";
import {BaseTest} from "./BaseTest.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract IdentityRegistryTest is BaseTest {
    function test_RegisterIdentity() public {
        uint64 expiry = uint64(vm.getBlockTimestamp() + 365 days);

        vm.expectEmit(address(registry));
        emit IIdentityRegistry.IdentityRegistered(alice, SPAIN, expiry);

        vm.prank(agent);
        registry.registerIdentity(alice, SPAIN, expiry);

        assertTrue(registry.isVerified(alice));
        assertTrue(registry.contains(alice));
        assertEq(registry.investorCountry(alice), SPAIN);
        assertEq(registry.identity(alice).kycExpiresAt, expiry);
    }

    function test_KycExpires() public {
        _register(alice);
        vm.warp(vm.getBlockTimestamp() + 365 days);
        assertFalse(registry.isVerified(alice), "KYC caducado no debe estar verificado");
        assertTrue(registry.contains(alice), "pero sigue registrado");
    }

    function test_UpdateIdentityRenewsKyc() public {
        _register(alice);
        vm.warp(vm.getBlockTimestamp() + 400 days);
        assertFalse(registry.isVerified(alice));

        vm.prank(agent);
        registry.updateIdentity(alice, MEXICO, uint64(vm.getBlockTimestamp() + 365 days));

        assertTrue(registry.isVerified(alice));
        assertEq(registry.investorCountry(alice), MEXICO);
    }

    function test_RemoveIdentity() public {
        _register(alice);
        vm.prank(agent);
        registry.removeIdentity(alice);
        assertFalse(registry.contains(alice));
        assertFalse(registry.isVerified(alice));
    }

    function test_BatchRegisterIdentity() public {
        address[] memory wallets = new address[](2);
        uint16[] memory countries = new uint16[](2);
        uint64[] memory expiries = new uint64[](2);
        (wallets[0], wallets[1]) = (alice, bob);
        (countries[0], countries[1]) = (SPAIN, MEXICO);
        (expiries[0], expiries[1]) = (uint64(vm.getBlockTimestamp() + 1 days), uint64(vm.getBlockTimestamp() + 2 days));

        vm.prank(agent);
        registry.batchRegisterIdentity(wallets, countries, expiries);

        assertTrue(registry.isVerified(alice));
        assertEq(registry.investorCountry(bob), MEXICO);
    }

    // ------------------------------------------------------------------
    // Reverts
    // ------------------------------------------------------------------

    function test_RevertWhen_CallerIsNotAgent() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, eve, AGENT_ROLE)
        );
        vm.prank(eve);
        registry.registerIdentity(eve, SPAIN, uint64(vm.getBlockTimestamp() + 1 days));
    }

    function test_RevertWhen_AlreadyRegistered() public {
        _register(alice);
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.AlreadyRegistered.selector, alice));
        vm.prank(agent);
        registry.registerIdentity(alice, SPAIN, uint64(vm.getBlockTimestamp() + 1 days));
    }

    function test_RevertWhen_ZeroAddress() public {
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        vm.prank(agent);
        registry.registerIdentity(address(0), SPAIN, uint64(vm.getBlockTimestamp() + 1 days));
    }

    function test_RevertWhen_InvalidCountry() public {
        uint64 expiry = uint64(vm.getBlockTimestamp() + 1 days);
        vm.startPrank(agent);
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.InvalidCountry.selector, 0));
        registry.registerIdentity(alice, 0, expiry);
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.InvalidCountry.selector, 1000));
        registry.registerIdentity(alice, 1000, expiry);
        vm.stopPrank();
    }

    function test_RevertWhen_KycExpiryNotInFuture() public {
        uint64 expiry = uint64(vm.getBlockTimestamp());
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.InvalidKycExpiry.selector, expiry));
        vm.prank(agent);
        registry.registerIdentity(alice, SPAIN, expiry);
    }

    function test_RevertWhen_UpdateOrRemoveUnregistered() public {
        vm.startPrank(agent);
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.NotRegistered.selector, alice));
        registry.updateIdentity(alice, SPAIN, uint64(vm.getBlockTimestamp() + 1 days));
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.NotRegistered.selector, alice));
        registry.removeIdentity(alice);
        vm.stopPrank();
    }

    function test_RevertWhen_BatchLengthMismatch() public {
        vm.expectRevert(IdentityRegistry.LengthMismatch.selector);
        vm.prank(agent);
        registry.batchRegisterIdentity(new address[](2), new uint16[](1), new uint64[](2));
    }

    function test_RevertWhen_DeployWithZeroAdmin() public {
        address impl = address(new IdentityRegistry());
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        new ERC1967Proxy(impl, abi.encodeCall(IdentityRegistry.initialize, (address(0))));
    }
}
