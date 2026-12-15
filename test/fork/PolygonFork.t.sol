// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PropertyDeployment} from "../../script/lib/PropertyDeployment.sol";
import {PropertyTokenV2} from "../mocks/PropertyTokenV2.sol";
import {IFiatToken, ISafe, ISafeProxyFactory} from "./interfaces/ISafe.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";

/// @notice Tests de integración contra el estado real de Polygon PoS:
///         - USDC nativo de Circle (FiatToken v2, con lista negra).
///         - Una Safe 2-de-3 real (singleton y factoría oficiales v1.4.1) como multisig de gobierno.
/// @dev Se omiten si no hay `POLYGON_RPC_URL`. Opcional: `FORK_BLOCK_NUMBER` para fijar el bloque
///      (requiere un nodo de archivo) y hacer las ejecuciones reproducibles.
///        POLYGON_RPC_URL=https://... forge test --match-path "test/fork/*" -vv
contract PolygonForkTest is Test {
    // Direcciones verificadas en https://developers.circle.com y https://github.com/safe-global/safe-deployments
    address internal constant USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    address internal constant SAFE_L2_SINGLETON = 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762;
    address internal constant SAFE_PROXY_FACTORY = 0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67;
    address internal constant SAFE_FALLBACK_HANDLER = 0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99;
    uint256 internal constant POLYGON_CHAIN_ID = 137;
    uint256 internal constant DELAY = 2 days;
    uint256 internal constant ONE_USDC = 1e6;

    bytes32 internal constant AGENT_ROLE = keccak256("AGENT_ROLE");

    ISafe internal safe;
    address[3] internal owners;
    uint256[3] internal ownerKeys;

    PropertyDeployment.Deployment internal d;
    address internal agent = makeAddr("agent");
    address internal depositor = makeAddr("depositor");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        string memory rpc = vm.envOr("POLYGON_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 forkBlock = vm.envOr("FORK_BLOCK_NUMBER", uint256(0));
        if (forkBlock == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, forkBlock);

        require(block.chainid == POLYGON_CHAIN_ID, "El RPC no es Polygon PoS");
        require(USDC.code.length > 0 && SAFE_L2_SINGLETON.code.length > 0, "Contratos de referencia no encontrados");

        _deploySafe();

        d = PropertyDeployment.deploy(
            PropertyDeployment.Config({
                name: "Inmueble Calle Mayor 1",
                symbol: "ICM1",
                decimals: 0,
                multisig: address(safe),
                agent: agent,
                depositor: depositor,
                usdc: USDC,
                timelockDelay: DELAY,
                maxSupply: 1000,
                maxHolders: 0,
                maxBalancePerInvestor: 0,
                lockupEndsAt: 0
            }),
            address(this)
        );

        vm.startPrank(agent);
        d.registry.registerIdentity(alice, 724, uint64(block.timestamp + 365 days));
        d.registry.registerIdentity(bob, 484, uint64(block.timestamp + 365 days));
        d.token.mint(alice, 600);
        d.token.mint(bob, 400);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _deploySafe() internal {
        address[] memory ownerList = new address[](3);
        for (uint256 i; i < 3; ++i) {
            (owners[i], ownerKeys[i]) = makeAddrAndKey(string.concat("safeOwner", vm.toString(i)));
            ownerList[i] = owners[i];
        }
        bytes memory init = abi.encodeCall(
            ISafe.setup, (ownerList, 2, address(0), "", SAFE_FALLBACK_HANDLER, address(0), 0, payable(address(0)))
        );
        safe =
            ISafe(ISafeProxyFactory(SAFE_PROXY_FACTORY).createProxyWithNonce(SAFE_L2_SINGLETON, init, block.timestamp));
    }

    /// @dev Firma y ejecuta una transacción de la Safe con los owners indicados.
    function _safeExec(address to, bytes memory data, uint256[] memory signers) internal returns (bool) {
        bytes memory signatures = _sign(to, data, signers);
        return _exec(to, data, signatures);
    }

    /// @dev Separado de `_exec` para poder usar `vm.expectRevert` justo antes de `execTransaction`
    ///      (expectRevert se aplica a la SIGUIENTE llamada externa, y aquí hay lecturas a la Safe).
    function _exec(address to, bytes memory data, bytes memory signatures) internal returns (bool) {
        return safe.execTransaction(to, 0, data, 0, 0, 0, 0, address(0), payable(address(0)), signatures);
    }

    /// @dev Firmas de los owners indicados, ordenadas por dirección (requisito de Safe).
    function _sign(address to, bytes memory data, uint256[] memory signers)
        internal
        view
        returns (bytes memory signatures)
    {
        bytes32 txHash = safe.getTransactionHash(to, 0, data, 0, 0, 0, 0, address(0), address(0), safe.nonce());

        // Safe exige las firmas ordenadas por dirección del firmante, de menor a mayor.
        for (uint256 i; i < signers.length; ++i) {
            for (uint256 j = i + 1; j < signers.length; ++j) {
                if (owners[signers[j]] < owners[signers[i]]) (signers[i], signers[j]) = (signers[j], signers[i]);
            }
        }
        for (uint256 i; i < signers.length; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKeys[signers[i]], txHash);
            signatures = abi.encodePacked(signatures, r, s, v);
        }
    }

    function _twoSigners() internal pure returns (uint256[] memory s) {
        s = new uint256[](2);
        (s[0], s[1]) = (0, 2);
    }

    /// @dev Emite USDC real: el test se hace pasar por el masterMinter de Circle y se configura como minter.
    function _mintUsdc(address to, uint256 amount) internal {
        IFiatToken usdc = IFiatToken(USDC);
        vm.prank(usdc.masterMinter());
        usdc.configureMinter(address(this), amount);
        usdc.mint(to, amount);
    }

    function _depositRent(uint256 amount) internal {
        _mintUsdc(depositor, amount);
        vm.startPrank(depositor);
        IERC20(USDC).approve(address(d.distributor), amount);
        d.distributor.depositRent(amount);
        vm.stopPrank();
    }

    function _blacklist(address account, bool on) internal {
        IFiatToken usdc = IFiatToken(USDC);
        vm.prank(usdc.blacklister());
        if (on) usdc.blacklist(account);
        else usdc.unBlacklist(account);
    }

    // ------------------------------------------------------------------
    // Tests
    // ------------------------------------------------------------------

    function test_Fork_EnvironmentIsRealPolygon() public view {
        assertEq(block.chainid, POLYGON_CHAIN_ID);
        assertEq(IFiatToken(USDC).decimals(), 6);
        assertEq(safe.VERSION(), "1.4.1");
        assertEq(safe.getThreshold(), 2);
        assertTrue(d.timelock.hasRole(d.timelock.PROPOSER_ROLE(), address(safe)));
    }

    function test_Fork_RentLifecycleWithNativeUsdc() public {
        _depositRent(1000 * ONE_USDC);
        assertEq(d.distributor.claimable(alice), 600 * ONE_USDC);

        vm.prank(alice);
        d.token.transfer(bob, 100);
        _depositRent(1000 * ONE_USDC);

        vm.prank(alice);
        assertEq(d.distributor.claim(), 1100 * ONE_USDC);
        vm.prank(bob);
        assertEq(d.distributor.claim(), 900 * ONE_USDC);
        assertEq(IERC20(USDC).balanceOf(alice), 1100 * ONE_USDC);
        assertEq(IERC20(USDC).balanceOf(address(d.distributor)), 0);
    }

    /// @dev Pull payment frente a la lista negra de USDC: bloquear a un inversor no bloquea a los demás.
    function test_Fork_UsdcBlacklistOnlyAffectsBlacklistedInvestor() public {
        _depositRent(1000 * ONE_USDC);
        _blacklist(alice, true);

        vm.expectRevert(bytes("Blacklistable: account is blacklisted"));
        vm.prank(alice);
        d.distributor.claim();

        vm.prank(bob);
        assertEq(d.distributor.claim(), 400 * ONE_USDC);

        // Lo devengado no se pierde: al salir de la lista negra, cobra.
        _blacklist(alice, false);
        vm.prank(alice);
        assertEq(d.distributor.claim(), 600 * ONE_USDC);
    }

    /// @dev Riesgo residual documentado: si Circle bloqueara el propio distribuidor, nadie podría cobrar.
    function test_Fork_BlacklistedDistributorFreezesAllClaims() public {
        _depositRent(1000 * ONE_USDC);
        _blacklist(address(d.distributor), true);

        vm.expectRevert(bytes("Blacklistable: account is blacklisted"));
        vm.prank(bob);
        d.distributor.claim();
        assertEq(d.distributor.claimable(bob), 400 * ONE_USDC, "la contabilidad se conserva");
    }

    /// @dev Gobierno real: Safe 2-de-3 → TimelockController → upgrade UUPS.
    function test_Fork_SafeUpgradesTokenThroughTimelock() public {
        _depositRent(1000 * ONE_USDC);
        address v2 = address(new PropertyTokenV2());
        bytes memory upgrade = abi.encodeCall(
            UUPSUpgradeable.upgradeToAndCall,
            (v2, abi.encodeCall(PropertyTokenV2.initializeV2, ("ipfs://prospecto", keccak256("doc"))))
        );
        bytes memory schedule =
            abi.encodeCall(TimelockController.schedule, (address(d.token), 0, upgrade, bytes32(0), bytes32(0), DELAY));
        bytes memory execute =
            abi.encodeCall(TimelockController.execute, (address(d.token), 0, upgrade, bytes32(0), bytes32(0)));

        // Una sola firma no alcanza el umbral (GS020: firmas insuficientes).
        bytes memory oneSignature = _sign(address(d.timelock), schedule, new uint256[](1));
        vm.expectRevert(bytes("GS020"));
        _exec(address(d.timelock), schedule, oneSignature);

        // Con 2 de 3 firmas se programa.
        assertTrue(_safeExec(address(d.timelock), schedule, _twoSigners()));

        // Antes del retraso, la ejecución falla (GS013: la llamada interna revirtió).
        bytes memory sigs = _sign(address(d.timelock), execute, _twoSigners());
        vm.expectRevert(bytes("GS013"));
        _exec(address(d.timelock), execute, sigs);

        vm.warp(block.timestamp + DELAY);
        assertTrue(_safeExec(address(d.timelock), execute, _twoSigners()));

        assertEq(d.token.version(), "2.0.0");
        assertEq(d.token.balanceOf(alice), 600);
        assertEq(d.distributor.claimable(alice), 600 * ONE_USDC);
        (string memory uri,) = PropertyTokenV2(address(d.token)).document();
        assertEq(uri, "ipfs://prospecto");
    }

    /// @dev Emergencia: la Safe actúa como guardián al instante, sin pasar por el timelock.
    function test_Fork_SafeGuardianActsImmediately() public {
        assertTrue(_safeExec(address(d.token), abi.encodeWithSignature("pause()"), _twoSigners()));
        assertTrue(d.token.paused());

        assertTrue(
            _safeExec(address(d.token), abi.encodeWithSignature("emergencyRevokeAgent(address)", agent), _twoSigners())
        );
        assertFalse(d.token.hasRole(AGENT_ROLE, agent));

        assertTrue(_safeExec(address(d.distributor), abi.encodeWithSignature("pause()"), _twoSigners()));
        assertTrue(d.distributor.paused());
    }

    /// @dev La Safe no puede saltarse el timelock para conceder roles ni actualizar.
    function test_Fork_SafeCannotBypassTimelock() public {
        bytes memory grant = abi.encodeWithSignature("grantRole(bytes32,address)", AGENT_ROLE, address(safe));
        bytes memory sigs = _sign(address(d.token), grant, _twoSigners());
        vm.expectRevert(bytes("GS013"));
        _exec(address(d.token), grant, sigs);

        bytes memory upgrade = abi.encodeCall(UUPSUpgradeable.upgradeToAndCall, (address(new PropertyTokenV2()), ""));
        sigs = _sign(address(d.token), upgrade, _twoSigners());
        vm.expectRevert(bytes("GS013"));
        _exec(address(d.token), upgrade, sigs);
    }
}
