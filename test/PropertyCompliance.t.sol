// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PropertyCompliance} from "../src/PropertyCompliance.sol";
import {PropertyToken} from "../src/PropertyToken.sol";
import {UpgradeableAccessControl} from "../src/utils/UpgradeableAccessControl.sol";
import {BaseTest} from "./BaseTest.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract PropertyComplianceTest is BaseTest {
    function setUp() public override {
        super.setUp();
        _register(alice);
        _register(bob);
        _register(carol);
    }

    function test_HolderCountTracksMintTransferAndBurn() public {
        _mint(alice, 100);
        _mint(bob, 100);
        assertEq(compliance.holderCount(), 2);

        vm.prank(alice);
        token.transfer(carol, 50); // carol entra, alice sigue
        assertEq(compliance.holderCount(), 3);

        vm.prank(alice);
        token.transfer(carol, 50); // alice sale
        assertEq(compliance.holderCount(), 2);

        vm.prank(bob);
        token.transfer(bob, 100); // auto-transferencia: sin cambios
        assertEq(compliance.holderCount(), 2);

        vm.prank(agent);
        token.burn(bob, 100);
        assertEq(compliance.holderCount(), 1);
    }

    function test_MaxBalancePerInvestor() public {
        vm.prank(admin);
        compliance.setMaxBalancePerInvestor(500);

        _mint(alice, 500);
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.TransferNotCompliant.selector, 3));
        vm.prank(agent);
        token.mint(alice, 1);
    }

    function test_MaxHolders() public {
        vm.prank(admin);
        compliance.setMaxHolders(2);
        _mint(alice, 100);
        _mint(bob, 100);

        // Un tercer titular no cabe...
        assertEq(compliance.detectTransferRestriction(address(0), carol, 1), compliance.MAX_HOLDERS_EXCEEDED());
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.TransferNotCompliant.selector, 4));
        vm.prank(alice);
        token.transfer(carol, 50);

        // ...salvo que el emisor venda todo y libere su plaza.
        vm.prank(alice);
        token.transfer(carol, 100);
        assertEq(compliance.holderCount(), 2);

        // Un titular existente siempre puede recibir más.
        vm.prank(carol);
        token.transfer(bob, 10);
    }

    function test_LockupBlocksTransfersButNotMint() public {
        uint64 lockupEnd = uint64(vm.getBlockTimestamp() + 180 days);
        vm.prank(admin);
        compliance.setLockupEndsAt(lockupEnd);

        _mint(alice, 100); // la emisión primaria está permitida durante el lock-up

        vm.expectRevert(abi.encodeWithSelector(PropertyToken.TransferNotCompliant.selector, 1));
        vm.prank(alice);
        token.transfer(bob, 10);

        vm.warp(lockupEnd);
        vm.prank(alice);
        token.transfer(bob, 10);
        assertEq(token.balanceOf(bob), 10);
    }

    function test_BlockedCountry() public {
        address kim = makeAddr("kim");
        _register(kim, NORTH_KOREA);
        vm.prank(admin);
        compliance.setCountryBlocked(NORTH_KOREA, true);

        assertFalse(compliance.canTransfer(address(0), kim, 1));
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.TransferNotCompliant.selector, 2));
        vm.prank(agent);
        token.mint(kim, 1);
    }

    function test_ZeroAndSelfTransfersAreAlwaysCompliant() public view {
        assertTrue(compliance.canTransfer(alice, bob, 0));
        assertTrue(compliance.canTransfer(alice, alice, 1));
    }

    function test_RevertWhen_BindTokenTwice() public {
        vm.expectRevert(PropertyCompliance.TokenAlreadyBound.selector);
        vm.prank(admin);
        compliance.bindToken(address(token));
    }

    function test_RevertWhen_BindTokenWithSupply() public {
        _mint(alice, 1);
        vm.startPrank(admin);
        PropertyCompliance fresh = _newCompliance(admin);
        vm.expectRevert(PropertyCompliance.TokenHasSupply.selector);
        fresh.bindToken(address(token));
        vm.stopPrank();
    }

    function test_RevertWhen_HooksCalledByNonToken() public {
        vm.startPrank(alice);
        vm.expectRevert(PropertyCompliance.OnlyToken.selector);
        compliance.created(alice, 1);
        vm.expectRevert(PropertyCompliance.OnlyToken.selector);
        compliance.transferred(alice, bob, 1);
        vm.expectRevert(PropertyCompliance.OnlyToken.selector);
        compliance.destroyed(alice, 1);
        vm.stopPrank();
    }

    function test_RevertWhen_DeployWithZeroAdmin() public {
        address impl = address(new PropertyCompliance());
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        new ERC1967Proxy(impl, abi.encodeCall(PropertyCompliance.initialize, (address(0), 0, 0, 0)));
    }

    function test_ZeroAmountOperationsDoNotChangeHolderCount() public {
        _mint(alice, 10);
        vm.prank(agent);
        token.mint(bob, 0); // created(…, 0)
        vm.prank(alice);
        token.transfer(carol, 0); // transferred(…, 0)
        vm.prank(agent);
        token.burn(alice, 0); // destroyed(…, 0)
        assertEq(compliance.holderCount(), 1);
    }

    function test_RevertWhen_BindZeroAddress() public {
        vm.startPrank(admin);
        PropertyCompliance fresh = _newCompliance(admin);
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        fresh.bindToken(address(0));
        vm.stopPrank();
    }

    /// @dev Para cualquier configuración de reglas y cualquier transferencia, el token acepta la transferencia
    ///      si y solo si el compliance devuelve 0, y revierte con exactamente el código que devuelve.
    function testFuzz_TokenEnforcesExactlyTheComplianceDecision(
        uint256 maxBalance,
        uint256 maxHolders,
        uint256 amount,
        bool lockupActive,
        bool carolHolds
    ) public {
        _mint(alice, 500);
        _mint(bob, 300);
        if (carolHolds) _mint(carol, 50);

        maxBalance = bound(maxBalance, 0, 1000);
        maxHolders = bound(maxHolders, 0, 4);
        amount = bound(amount, 1, 500);
        vm.startPrank(admin);
        compliance.setMaxBalancePerInvestor(maxBalance);
        compliance.setMaxHolders(maxHolders);
        if (lockupActive) compliance.setLockupEndsAt(uint64(vm.getBlockTimestamp() + 1 days));
        vm.stopPrank();

        uint8 code = compliance.detectTransferRestriction(alice, carol, amount);
        if (code == 0) {
            vm.prank(alice);
            token.transfer(carol, amount);
            assertEq(token.balanceOf(carol), (carolHolds ? 50 : 0) + amount);
        } else {
            vm.expectRevert(abi.encodeWithSelector(PropertyToken.TransferNotCompliant.selector, code));
            vm.prank(alice);
            token.transfer(carol, amount);
        }
    }

    function test_GettersReflectConfiguration() public {
        vm.startPrank(admin);
        compliance.setMaxBalancePerInvestor(77);
        compliance.setLockupEndsAt(123);
        vm.stopPrank();
        assertEq(compliance.maxBalancePerInvestor(), 77);
        assertEq(compliance.lockupEndsAt(), 123);
        assertEq(compliance.token(), address(token));
        assertEq(address(token.compliance()), address(compliance));
    }

    function test_SelfTransferDoesNotChangeHolderCount() public {
        _mint(alice, 10);
        vm.prank(alice);
        token.transfer(alice, 10);
        assertEq(compliance.holderCount(), 1);
        assertEq(token.balanceOf(alice), 10);
    }
}
