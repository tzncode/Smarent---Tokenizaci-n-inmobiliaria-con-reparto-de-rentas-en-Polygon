// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PropertyToken} from "../../../src/PropertyToken.sol";
import {RentDistributor} from "../../../src/RentDistributor.sol";
import {MockUSDC} from "../../mocks/MockUSDC.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";
import {Test} from "forge-std/Test.sol";

/// @notice "Handler" del fuzzer de invariantes: expone acciones realistas con parámetros acotados, para que
///         el fuzzer explore secuencias válidas en lugar de perder tiempo en llamadas que siempre revierten.
///         Incluye operaciones de gobierno: upgrades reales por el timelock (V1 ↔ V2) y pausas del guardián.
contract PropertyHandler is Test {
    struct Context {
        PropertyToken token;
        RentDistributor distributor;
        MockUSDC usdc;
        TimelockController timelock;
        address multisig;
        address agent;
        address depositor;
        address v1Implementation;
        address v2Implementation;
    }

    Context internal ctx;
    address[] internal _actors;

    // Contadores para ver en el informe qué se ha ejercitado.
    mapping(bytes32 action => uint256 count) public calls;

    constructor(Context memory ctx_, address[] memory actors_) {
        ctx = ctx_;
        _actors = actors_;
    }

    function actors() external view returns (address[] memory) {
        return _actors;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return _actors[seed % _actors.length];
    }

    function _free(address wallet) internal view returns (uint256) {
        return ctx.token.balanceOf(wallet) - ctx.token.getFrozenTokens(wallet);
    }

    // ------------------------------------------------------------------
    // Operativa de inversores y agente
    // ------------------------------------------------------------------

    function mint(uint256 toSeed, uint256 amount) external {
        amount = bound(amount, 1, 1_000_000);
        vm.prank(ctx.agent);
        ctx.token.mint(_actor(toSeed), amount);
        calls["mint"]++;
    }

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _actor(fromSeed);
        address to = _actor(toSeed);
        uint256 free = _free(from);
        if (ctx.token.paused() || free == 0 || ctx.token.isFrozen(from) || ctx.token.isFrozen(to)) return;
        amount = bound(amount, 1, free);
        vm.prank(from);
        ctx.token.transfer(to, amount);
        calls["transfer"]++;
    }

    function burn(uint256 fromSeed, uint256 amount) external {
        address from = _actor(fromSeed);
        uint256 balance = ctx.token.balanceOf(from);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);
        vm.prank(ctx.agent);
        ctx.token.burn(from, amount);
        calls["burn"]++;
    }

    function forcedTransfer(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _actor(fromSeed);
        uint256 balance = ctx.token.balanceOf(from);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);
        vm.prank(ctx.agent);
        ctx.token.forcedTransfer(from, _actor(toSeed), amount);
        calls["forcedTransfer"]++;
    }

    function freezePartial(uint256 seed, uint256 amount) external {
        address wallet = _actor(seed);
        uint256 free = _free(wallet);
        if (free == 0) return;
        amount = bound(amount, 1, free);
        vm.prank(ctx.agent);
        ctx.token.freezePartialTokens(wallet, amount);
        calls["freezePartial"]++;
    }

    function toggleFrozen(uint256 seed) external {
        address wallet = _actor(seed);
        // Leer el estado ANTES del prank: `token.isFrozen()` como argumento consumiría el prank.
        bool frozen = ctx.token.isFrozen(wallet);
        vm.prank(ctx.agent);
        ctx.token.setAddressFrozen(wallet, !frozen);
        calls["toggleFrozen"]++;
    }

    function depositRent(uint256 amount) external {
        if (ctx.token.totalSupply() == 0 || ctx.distributor.paused()) return;
        amount = bound(amount, 1, 1_000_000_000e6);
        ctx.usdc.mint(ctx.depositor, amount);
        vm.startPrank(ctx.depositor);
        ctx.usdc.approve(address(ctx.distributor), amount);
        ctx.distributor.depositRent(amount);
        vm.stopPrank();
        calls["depositRent"]++;
    }

    /// @dev Alguien envía USDC directamente al distribuidor (sin depositRent).
    function donate(uint256 amount) external {
        amount = bound(amount, 1, 1_000_000e6);
        ctx.usdc.mint(address(ctx.distributor), amount);
        calls["donate"]++;
    }

    function distributeSurplus() external {
        if (ctx.token.totalSupply() == 0 || ctx.distributor.paused() || ctx.distributor.surplusBalance() == 0) return;
        vm.prank(ctx.depositor);
        ctx.distributor.distributeSurplus();
        calls["distributeSurplus"]++;
    }

    function claim(uint256 seed) external {
        address wallet = _actor(seed);
        if (ctx.distributor.paused() || ctx.distributor.claimable(wallet) == 0 || ctx.token.isFrozen(wallet)) return;
        vm.prank(wallet);
        ctx.distributor.claim();
        calls["claim"]++;
    }

    // ------------------------------------------------------------------
    // Gobierno
    // ------------------------------------------------------------------

    /// @dev Upgrade real: la multisig programa en el timelock, se espera el retraso y se ejecuta.
    function upgradeToken(bool toV2) external {
        address impl = toV2 ? ctx.v2Implementation : ctx.v1Implementation;
        bytes memory data = abi.encodeCall(UUPSUpgradeable.upgradeToAndCall, (impl, ""));
        bytes32 salt = bytes32(calls["upgradeToken"]);
        uint256 delay = ctx.timelock.getMinDelay();

        vm.prank(ctx.multisig);
        ctx.timelock.schedule(address(ctx.token), 0, data, bytes32(0), salt, delay);
        vm.warp(vm.getBlockTimestamp() + delay);
        vm.prank(ctx.multisig);
        ctx.timelock.execute(address(ctx.token), 0, data, bytes32(0), salt);
        calls["upgradeToken"]++;
    }

    function toggleTokenPause() external {
        bool paused = ctx.token.paused();
        vm.prank(ctx.multisig);
        if (paused) ctx.token.unpause();
        else ctx.token.pause();
        calls["toggleTokenPause"]++;
    }

    function toggleDistributorPause() external {
        bool paused = ctx.distributor.paused();
        vm.prank(ctx.multisig);
        if (paused) ctx.distributor.unpause();
        else ctx.distributor.pause();
        calls["toggleDistributorPause"]++;
    }
}
