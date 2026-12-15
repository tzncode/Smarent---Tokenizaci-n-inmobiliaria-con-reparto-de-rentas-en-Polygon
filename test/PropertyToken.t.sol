// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IdentityRegistry} from "../src/IdentityRegistry.sol";
import {PropertyCompliance} from "../src/PropertyCompliance.sol";
import {PropertyToken} from "../src/PropertyToken.sol";
import {RentDistributor} from "../src/RentDistributor.sol";
import {IRentDistributor} from "../src/interfaces/IRentDistributor.sol";
import {UpgradeableAccessControl} from "../src/utils/UpgradeableAccessControl.sol";
import {BaseTest} from "./BaseTest.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

contract PropertyTokenTest is BaseTest {
    function setUp() public override {
        super.setUp();
        _register(alice);
        _register(bob);
        _register(carol);
        _mint(alice, 600);
        _mint(bob, 400);
    }

    function test_Metadata() public view {
        assertEq(token.name(), "Inmueble Calle Mayor 1");
        assertEq(token.symbol(), "ICM1");
        assertEq(token.decimals(), 0, "1 token = 1 participacion entera");
        assertEq(token.totalSupply(), 1000);
    }

    // ------------------------------------------------------------------
    // Emisión
    // ------------------------------------------------------------------

    function test_RevertWhen_MintToUnverified() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.RecipientNotVerified.selector, eve));
        vm.prank(agent);
        token.mint(eve, 1);
    }

    function test_RevertWhen_MintByNonAgent() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, alice, AGENT_ROLE)
        );
        vm.prank(alice);
        token.mint(alice, 1);
    }

    function test_MintAllowedWhilePaused() public {
        vm.startPrank(agent);
        token.pause();
        token.mint(carol, 10);
        vm.stopPrank();
        assertEq(token.balanceOf(carol), 10);
    }

    function test_BatchMint() public {
        address[] memory to = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        (to[0], to[1]) = (carol, alice);
        (amounts[0], amounts[1]) = (5, 7);

        vm.prank(agent);
        token.batchMint(to, amounts);

        assertEq(token.balanceOf(carol), 5);
        assertEq(token.balanceOf(alice), 607);
    }

    function test_RevertWhen_BatchMintLengthMismatch() public {
        vm.expectRevert(PropertyToken.LengthMismatch.selector);
        vm.prank(agent);
        token.batchMint(new address[](1), new uint256[](2));
    }

    // ------------------------------------------------------------------
    // Transferencias
    // ------------------------------------------------------------------

    function test_TransferBetweenVerifiedInvestors() public {
        vm.prank(alice);
        assertTrue(token.transfer(carol, 100));
        assertEq(token.balanceOf(alice), 500);
        assertEq(token.balanceOf(carol), 100);
    }

    function test_RevertWhen_TransferToUnverified() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.RecipientNotVerified.selector, eve));
        vm.prank(alice);
        token.transfer(eve, 1);
    }

    function test_RevertWhen_RecipientKycExpired() public {
        vm.warp(vm.getBlockTimestamp() + 366 days);
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.RecipientNotVerified.selector, bob));
        vm.prank(alice);
        token.transfer(bob, 1);
    }

    function test_RevertWhen_TransferFromToUnverified() public {
        vm.prank(alice);
        token.approve(eve, 100);
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.RecipientNotVerified.selector, eve));
        vm.prank(eve);
        token.transferFrom(alice, eve, 100);
    }

    function test_TransferFromWithAllowance() public {
        vm.prank(alice);
        token.approve(eve, 100);
        vm.prank(eve);
        token.transferFrom(alice, carol, 100);
        assertEq(token.balanceOf(carol), 100);
        assertEq(token.allowance(alice, eve), 0);
    }

    function test_RevertWhen_Paused() public {
        vm.prank(agent);
        token.pause();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vm.prank(alice);
        token.transfer(bob, 1);
    }

    // ------------------------------------------------------------------
    // Congelación
    // ------------------------------------------------------------------

    function test_RevertWhen_SenderFrozen() public {
        vm.prank(agent);
        token.setAddressFrozen(alice, true);
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.WalletIsFrozen.selector, alice));
        vm.prank(alice);
        token.transfer(bob, 1);
    }

    function test_RevertWhen_RecipientFrozen() public {
        vm.prank(agent);
        token.setAddressFrozen(bob, true);
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.WalletIsFrozen.selector, bob));
        vm.prank(alice);
        token.transfer(bob, 1);
    }

    function test_PartialFreezeLimitsTransfers() public {
        vm.prank(agent);
        token.freezePartialTokens(alice, 500);
        assertEq(token.getFrozenTokens(alice), 500);

        vm.prank(alice);
        token.transfer(bob, 100); // los 100 libres

        vm.expectRevert(abi.encodeWithSelector(PropertyToken.InsufficientUnfrozenBalance.selector, alice, 0, 1));
        vm.prank(alice);
        token.transfer(bob, 1);
    }

    function test_UnfreezePartialTokens() public {
        vm.startPrank(agent);
        token.freezePartialTokens(alice, 500);
        token.unfreezePartialTokens(alice, 200);
        vm.stopPrank();
        assertEq(token.getFrozenTokens(alice), 300);
    }

    function test_RevertWhen_FreezeExceedsBalance() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.FreezeExceedsBalance.selector, alice, 600, 601));
        vm.prank(agent);
        token.freezePartialTokens(alice, 601);
    }

    function test_RevertWhen_UnfreezeExceedsFrozen() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.UnfreezeExceedsFrozen.selector, alice, 0, 1));
        vm.prank(agent);
        token.unfreezePartialTokens(alice, 1);
    }

    // ------------------------------------------------------------------
    // Acciones de agente
    // ------------------------------------------------------------------

    function test_ForcedTransferBypassesPauseFreezeAndCompliance() public {
        vm.prank(admin);
        compliance.setLockupEndsAt(uint64(vm.getBlockTimestamp() + 30 days));

        vm.startPrank(agent);
        token.pause();
        token.setAddressFrozen(alice, true);
        token.freezePartialTokens(alice, 550);
        token.forcedTransfer(alice, carol, 100);
        vm.stopPrank();

        assertEq(token.balanceOf(carol), 100);
        // Tenía 50 libres: se descongelan 50 para cubrir los 100 → quedan 500 congelados.
        assertEq(token.getFrozenTokens(alice), 500);
    }

    function test_RevertWhen_ForcedTransferToUnverified() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.RecipientNotVerified.selector, eve));
        vm.prank(agent);
        token.forcedTransfer(alice, eve, 1);
    }

    function test_RevertWhen_ForcedTransferExceedsBalance() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, alice, 600, 601));
        vm.prank(agent);
        token.forcedTransfer(alice, carol, 601);
    }

    function test_BurnUnfreezesWhatIsNeeded() public {
        vm.startPrank(agent);
        token.freezePartialTokens(alice, 600);
        token.burn(alice, 250);
        vm.stopPrank();
        assertEq(token.balanceOf(alice), 350);
        assertEq(token.getFrozenTokens(alice), 350);
        assertEq(token.totalSupply(), 750);
    }

    function test_RecoveryAddressMovesTokensFreezeAndRent() public {
        address aliceNew = makeAddr("aliceNew");
        _register(aliceNew);
        _depositRent(1000 * ONE_USDC); // alice tiene derecho a 600 USDC

        vm.startPrank(agent);
        token.freezePartialTokens(alice, 100);
        token.setAddressFrozen(alice, true);
        token.recoveryAddress(alice, aliceNew);
        vm.stopPrank();

        assertEq(token.balanceOf(alice), 0);
        assertEq(token.balanceOf(aliceNew), 600);
        assertEq(token.getFrozenTokens(alice), 0);
        assertEq(token.getFrozenTokens(aliceNew), 100);
        assertTrue(token.isFrozen(aliceNew));
        assertEq(distributor.claimable(alice), 0);
        assertEq(distributor.claimable(aliceNew), 600 * ONE_USDC);
        assertEq(compliance.holderCount(), 2, "la wallet perdida deja de contar como titular");
    }

    function test_RevertWhen_RecoveryWithNothingToRecover() public {
        vm.expectRevert(PropertyToken.NothingToRecover.selector);
        vm.prank(agent);
        token.recoveryAddress(carol, alice);
    }

    function test_RevertWhen_RecoveryToUnverified() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.RecipientNotVerified.selector, eve));
        vm.prank(agent);
        token.recoveryAddress(alice, eve);
    }

    // ------------------------------------------------------------------
    // Configuración
    // ------------------------------------------------------------------

    function test_RevertWhen_RentDistributorSetTwice() public {
        vm.expectRevert(PropertyToken.RentDistributorAlreadySet.selector);
        vm.prank(admin);
        token.setRentDistributor(IRentDistributor(address(distributor)));
    }

    function test_RevertWhen_RentDistributorForOtherToken() public {
        vm.startPrank(admin);
        PropertyCompliance c = _newCompliance(admin);
        PropertyToken other = _newToken(admin, registry, c);
        vm.expectRevert(PropertyToken.InvalidRentDistributor.selector);
        other.setRentDistributor(distributor); // pertenece a `token`, no a `other`
        vm.stopPrank();
    }

    function test_SetIdentityRegistryOnlyAdmin() public {
        IdentityRegistry newRegistry = _newRegistry(admin);

        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, agent, DEFAULT_ADMIN_ROLE)
        );
        vm.prank(agent);
        token.setIdentityRegistry(newRegistry);

        vm.prank(admin);
        token.setIdentityRegistry(newRegistry);
        assertEq(address(token.identityRegistry()), address(newRegistry));
        // En el registro nuevo nadie está verificado todavía.
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.RecipientNotVerified.selector, bob));
        vm.prank(alice);
        token.transfer(bob, 1);
    }

    function test_ApproveIsStandardErc20() public {
        // approve en sí está permitido (es estándar ERC-20); las reglas se aplican al mover tokens.
        vm.prank(alice);
        assertTrue(IERC20(address(token)).approve(eve, 1));
    }

    function test_RevertWhen_DeployWithZeroAddress() public {
        address impl = address(new PropertyToken());
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        new ERC1967Proxy(
            impl, abi.encodeCall(PropertyToken.initialize, ("X", "X", 0, address(0), registry, compliance))
        );
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        new ERC1967Proxy(
            impl,
            abi.encodeCall(PropertyToken.initialize, ("X", "X", 0, admin, IdentityRegistry(address(0)), compliance))
        );
    }

    function test_RentDistributorIsWired() public view {
        assertEq(address(token.rentDistributor()), address(distributor));
        assertEq(address(RentDistributor(address(distributor)).propertyToken()), address(token));
    }

    function test_UnpauseRestoresTransfers() public {
        vm.startPrank(agent);
        token.pause();
        token.unpause();
        vm.stopPrank();
        vm.prank(alice);
        token.transfer(bob, 1);
        assertEq(token.balanceOf(bob), 401);
    }

    function test_RevertWhen_SettingZeroAddresses() public {
        vm.startPrank(admin);
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        token.setIdentityRegistry(IdentityRegistry(address(0)));

        PropertyCompliance c = _newCompliance(admin);
        PropertyToken other = _newToken(admin, registry, c);
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        other.setRentDistributor(IRentDistributor(address(0)));
        vm.stopPrank();
    }

    function test_RevertWhen_InitializeWithZeroCompliance() public {
        address impl = address(new PropertyToken());
        vm.expectRevert(UpgradeableAccessControl.ZeroAddress.selector);
        new ERC1967Proxy(
            impl,
            abi.encodeCall(PropertyToken.initialize, ("X", "X", 0, admin, registry, PropertyCompliance(address(0))))
        );
    }

    // ------------------------------------------------------------------
    // Límite de emisión (hallazgo de la auditoría interna)
    // ------------------------------------------------------------------

    function test_RevertWhen_MintExceedsMaxSupply() public {
        vm.prank(admin);
        token.setMaxSupply(1100);
        _mint(carol, 100); // justo hasta el tope

        vm.expectRevert(abi.encodeWithSelector(PropertyToken.MaxSupplyExceeded.selector, 1100, 1101));
        vm.prank(agent);
        token.mint(carol, 1);
    }

    function test_NewTokenCannotMintUntilMaxSupplyIsSet() public {
        PropertyCompliance c = _newCompliance(admin);
        PropertyToken fresh = _newToken(admin, registry, c);
        vm.startPrank(admin);
        c.bindToken(address(fresh));
        fresh.grantRole(AGENT_ROLE, agent);
        vm.stopPrank();
        assertEq(fresh.maxSupply(), 0, "seguro por defecto");

        vm.expectRevert(abi.encodeWithSelector(PropertyToken.MaxSupplyExceeded.selector, 0, 1));
        vm.prank(agent);
        fresh.mint(alice, 1);
    }

    function test_RevertWhen_MaxSupplyBelowTotalSupply() public {
        vm.expectRevert(abi.encodeWithSelector(PropertyToken.MaxSupplyBelowTotalSupply.selector, 999, 1000));
        vm.prank(admin);
        token.setMaxSupply(999);
    }

    function test_RevertWhen_AgentChangesMaxSupply() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, agent, DEFAULT_ADMIN_ROLE)
        );
        vm.prank(agent);
        token.setMaxSupply(type(uint256).max);
    }

    function testFuzz_SupplyNeverExceedsCap(uint256 cap, uint256 amount) public {
        cap = bound(cap, 1000, 1e12);
        amount = bound(amount, 1, 2e12);
        vm.prank(admin);
        token.setMaxSupply(cap);

        if (1000 + amount > cap) {
            vm.expectRevert(abi.encodeWithSelector(PropertyToken.MaxSupplyExceeded.selector, cap, 1000 + amount));
        }
        vm.prank(agent);
        token.mint(carol, amount);
        assertLe(token.totalSupply(), cap);
    }
}
