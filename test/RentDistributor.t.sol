// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PropertyDeployment} from "../script/lib/PropertyDeployment.sol";
import {PropertyToken} from "../src/PropertyToken.sol";
import {RentDistributor} from "../src/RentDistributor.sol";
import {BaseTest} from "./BaseTest.sol";
import {MockFeeToken} from "./mocks/MockFeeToken.sol";
import {MockUSDC} from "./mocks/MockUSDC.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract RentDistributorTest is BaseTest {
    function setUp() public override {
        super.setUp();
        _register(alice);
        _register(bob);
        _register(carol);
    }

    function _mintDefault() internal {
        _mint(alice, 600);
        _mint(bob, 400);
    }

    // ------------------------------------------------------------------
    // Reparto
    // ------------------------------------------------------------------

    function test_DistributesProportionally() public {
        _mintDefault();
        _depositRent(1000 * ONE_USDC);

        assertEq(distributor.claimable(alice), 600 * ONE_USDC);
        assertEq(distributor.claimable(bob), 400 * ONE_USDC);
        assertEq(distributor.claimable(carol), 0);
        assertEq(distributor.totalDeposited(), 1000 * ONE_USDC);
    }

    function test_ClaimPaysAndResets() public {
        _mintDefault();
        _depositRent(1000 * ONE_USDC);

        vm.expectEmit(address(distributor));
        emit RentDistributor.RentClaimed(alice, 600 * ONE_USDC);
        vm.prank(alice);
        uint256 paid = distributor.claim();

        assertEq(paid, 600 * ONE_USDC);
        assertEq(usdc.balanceOf(alice), 600 * ONE_USDC);
        assertEq(distributor.claimable(alice), 0);
        assertEq(distributor.totalClaimed(), 600 * ONE_USDC);
        assertEq(usdc.balanceOf(address(distributor)), 400 * ONE_USDC);
    }

    function test_RentAccruedBeforeTransferStaysWithSeller() public {
        _mintDefault();
        _depositRent(1000 * ONE_USDC); // mes 1: alice 600, bob 400

        vm.prank(alice);
        token.transfer(carol, 600); // alice vende todo a carol

        _depositRent(1000 * ONE_USDC); // mes 2: carol 600, bob 400

        assertEq(distributor.claimable(alice), 600 * ONE_USDC, "alice conserva lo del mes 1");
        assertEq(distributor.claimable(carol), 600 * ONE_USDC, "carol solo cobra el mes 2");
        assertEq(distributor.claimable(bob), 800 * ONE_USDC);
    }

    function test_MultipleDepositsAndPartialClaims() public {
        _mintDefault();
        _depositRent(100 * ONE_USDC);
        vm.prank(bob);
        distributor.claim(); // 40
        _depositRent(300 * ONE_USDC);

        assertEq(distributor.claimable(alice), 240 * ONE_USDC);
        assertEq(distributor.claimable(bob), 120 * ONE_USDC);
        assertEq(usdc.balanceOf(bob), 40 * ONE_USDC);
    }

    function test_DepositRemainderIsCarriedOver() public {
        _mint(alice, 1);
        _mint(bob, 1);
        _mint(carol, 1);

        _depositRent(100); // 100 unidades / 3 tokens = 33 cada uno, sobra 1
        assertEq(distributor.claimable(alice), 33);

        _depositRent(2); // 1 (resto) + 2 = 3 → 1 más para cada uno
        assertEq(distributor.claimable(alice), 34);
        assertEq(distributor.claimable(bob), 34);
        assertEq(distributor.claimable(carol), 34);
    }

    function test_FractionalAmountsAreNotLostBetweenClaims() public {
        _mint(alice, 2);
        _mint(bob, 1);
        _depositRent(1); // alice tiene 0,666 unidades, bob 0,333
        assertEq(distributor.claimable(alice), 0);

        _depositRent(1); // alice 1,333 → puede cobrar 1
        vm.prank(alice);
        assertEq(distributor.claim(), 1);

        _depositRent(1); // alice 0,333 + 0,666 = 1 → la fracción guardada se suma
        assertEq(distributor.claimable(alice), 1);
    }

    function test_BurnedHolderKeepsAccruedRent() public {
        _mintDefault();
        _depositRent(1000 * ONE_USDC);
        vm.prank(agent);
        token.burn(alice, 600);

        _depositRent(400 * ONE_USDC); // ahora todo para bob
        assertEq(distributor.claimable(alice), 600 * ONE_USDC);
        assertEq(distributor.claimable(bob), 800 * ONE_USDC);
    }

    function test_ForcedTransferSettlesRentFirst() public {
        _mintDefault();
        _depositRent(1000 * ONE_USDC);
        vm.prank(agent);
        token.forcedTransfer(alice, carol, 300);
        _depositRent(1000 * ONE_USDC);

        assertEq(distributor.claimable(alice), 900 * ONE_USDC);
        assertEq(distributor.claimable(carol), 300 * ONE_USDC);
    }

    function test_TokensWithTransferFeeAreAccountedByAmountReceived() public {
        MockFeeToken feeToken = new MockFeeToken();
        PropertyDeployment.Deployment memory fd = _deploySystem(address(feeToken));
        (PropertyToken t, RentDistributor d) = (fd.token, fd.distributor);
        vm.startPrank(agent);
        fd.registry.registerIdentity(alice, SPAIN, uint64(vm.getBlockTimestamp() + 365 days));
        t.mint(alice, 10);
        vm.stopPrank();

        feeToken.mint(depositor, 1000);
        vm.startPrank(depositor);
        feeToken.approve(address(d), 1000);
        d.depositRent(1000);
        vm.stopPrank();

        assertEq(d.totalDeposited(), 990, "se contabiliza lo recibido, no lo pedido");
        assertEq(d.claimable(alice), 990);
    }

    // ------------------------------------------------------------------
    // Reverts
    // ------------------------------------------------------------------

    function test_RevertWhen_ClaimWithExpiredKyc() public {
        _mintDefault();
        _depositRent(1000 * ONE_USDC);
        vm.warp(vm.getBlockTimestamp() + 366 days);

        vm.expectRevert(abi.encodeWithSelector(RentDistributor.NotVerified.selector, alice));
        vm.prank(alice);
        distributor.claim();

        // Renovado el KYC, puede cobrar lo acumulado.
        vm.prank(agent);
        registry.updateIdentity(alice, SPAIN, uint64(vm.getBlockTimestamp() + 365 days));
        vm.prank(alice);
        assertEq(distributor.claim(), 600 * ONE_USDC);
    }

    function test_RevertWhen_ClaimFromFrozenWallet() public {
        _mintDefault();
        _depositRent(1000 * ONE_USDC);
        vm.prank(agent);
        token.setAddressFrozen(alice, true);

        vm.expectRevert(abi.encodeWithSelector(RentDistributor.WalletIsFrozen.selector, alice));
        vm.prank(alice);
        distributor.claim();
    }

    function test_RevertWhen_NothingToClaim() public {
        _mintDefault();
        vm.expectRevert(RentDistributor.NothingToClaim.selector);
        vm.prank(alice);
        distributor.claim();
    }

    function test_RevertWhen_DepositZero() public {
        _mintDefault();
        vm.expectRevert(RentDistributor.ZeroAmount.selector);
        vm.prank(depositor);
        distributor.depositRent(0);
    }

    function test_RevertWhen_DepositWithoutSupply() public {
        vm.expectRevert(RentDistributor.NoTokenSupply.selector);
        vm.prank(depositor);
        distributor.depositRent(1);
    }

    function test_RevertWhen_DepositByNonDepositor() public {
        _mintDefault();
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, alice, DEPOSITOR_ROLE)
        );
        vm.prank(alice);
        distributor.depositRent(1);
    }

    function test_RevertWhen_HooksCalledByNonToken() public {
        vm.startPrank(alice);
        vm.expectRevert(RentDistributor.OnlyToken.selector);
        distributor.updateAccounts(alice, bob);
        vm.expectRevert(RentDistributor.OnlyToken.selector);
        distributor.migrateAccount(alice, bob);
        vm.stopPrank();
    }

    function test_RecoverERC20ButNeverPaymentToken() public {
        MockUSDC other = new MockUSDC();
        other.mint(address(distributor), 5);

        vm.startPrank(admin);
        distributor.recoverERC20(IERC20(address(other)), admin, 5);
        assertEq(other.balanceOf(admin), 5);

        vm.expectRevert(RentDistributor.CannotRecoverPaymentToken.selector);
        distributor.recoverERC20(IERC20(address(usdc)), admin, 1);
        vm.stopPrank();
    }

    function test_RevertWhen_DeployWithZeroAddress() public {
        vm.expectRevert(RentDistributor.ZeroAddress.selector);
        new RentDistributor(admin, token, IERC20(address(0)));
    }

    // ------------------------------------------------------------------
    // Fuzzing
    // ------------------------------------------------------------------

    /// @dev Para cualquier reparto de tokens y cualquier renta, cada uno recibe su parte proporcional,
    ///      nunca más, y como mucho 1 unidad menos: el acumulador redondea dos veces (renta por token y
    ///      renta × balance). Ese polvo no se pierde: el resto se arrastra al siguiente depósito.
    function testFuzz_SplitIsProportional(uint64 aliceTokens, uint64 bobTokens, uint128 rent) public {
        aliceTokens = uint64(bound(aliceTokens, 1, 1e12));
        bobTokens = uint64(bound(bobTokens, 1, 1e12));
        rent = uint128(bound(rent, 1, 1e15)); // hasta 1.000 millones de USDC

        _mint(alice, aliceTokens);
        _mint(bob, bobTokens);
        _depositRent(rent);

        uint256 supply = uint256(aliceTokens) + bobTokens;
        uint256 a = distributor.claimable(alice);
        uint256 b = distributor.claimable(bob);

        uint256 exactA = uint256(rent) * aliceTokens / supply;
        uint256 exactB = uint256(rent) * bobTokens / supply;
        assertLe(a, exactA, "nunca se paga de mas");
        assertLe(b, exactB, "nunca se paga de mas");
        assertApproxEqAbs(a, exactA, 1);
        assertApproxEqAbs(b, exactB, 1);
        assertLe(a + b, rent, "nunca se reparte mas de lo depositado");
        assertLe(rent - (a + b), 2, "como mucho se pierde 1 unidad por titular por redondeo");
    }

    /// @dev Transferir tokens no altera lo ya devengado por nadie.
    function testFuzz_TransferDoesNotChangeAccruedRent(uint256 amount, uint128 rent) public {
        _mintDefault();
        rent = uint128(bound(rent, 1, 1e15));
        amount = bound(amount, 1, 600);
        _depositRent(rent);

        uint256 aliceBefore = distributor.claimable(alice);
        uint256 carolBefore = distributor.claimable(carol);

        vm.prank(alice);
        token.transfer(carol, amount);

        assertEq(distributor.claimable(alice), aliceBefore);
        assertEq(distributor.claimable(carol), carolBefore);
    }

    function test_RevertWhen_RecoverERC20ToZeroAddress() public {
        MockUSDC other = new MockUSDC();
        vm.expectRevert(RentDistributor.ZeroAddress.selector);
        vm.prank(admin);
        distributor.recoverERC20(IERC20(address(other)), address(0), 1);
    }

    // ------------------------------------------------------------------
    // USDC enviado directamente al contrato (hallazgo de la auditoría interna)
    // ------------------------------------------------------------------

    function test_DirectTransfersCanBeDistributedAsRent() public {
        _mintDefault();
        usdc.mint(address(distributor), 500 * ONE_USDC); // alguien envía USDC sin usar depositRent
        assertEq(distributor.surplusBalance(), 500 * ONE_USDC);
        assertEq(distributor.claimable(alice), 0);

        vm.prank(depositor);
        distributor.distributeSurplus();

        assertEq(distributor.surplusBalance(), 0);
        assertEq(distributor.claimable(alice), 300 * ONE_USDC);
        assertEq(distributor.claimable(bob), 200 * ONE_USDC);
        assertEq(distributor.totalDeposited(), 500 * ONE_USDC);
    }

    function test_RevertWhen_NoSurplusToDistribute() public {
        _mintDefault();
        _depositRent(100 * ONE_USDC);
        vm.expectRevert(RentDistributor.ZeroAmount.selector);
        vm.prank(depositor);
        distributor.distributeSurplus();
    }

    function test_RevertWhen_SurplusWithoutSupply() public {
        usdc.mint(address(distributor), 1);
        vm.expectRevert(RentDistributor.NoTokenSupply.selector);
        vm.prank(depositor);
        distributor.distributeSurplus();
    }

    function test_RevertWhen_NonDepositorDistributesSurplus() public {
        _mintDefault();
        usdc.mint(address(distributor), 1);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, eve, DEPOSITOR_ROLE)
        );
        vm.prank(eve);
        distributor.distributeSurplus();
    }
}
