// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PropertyDeployment} from "../script/lib/PropertyDeployment.sol";
import {IdentityRegistry} from "../src/IdentityRegistry.sol";
import {PropertyCompliance} from "../src/PropertyCompliance.sol";
import {PropertyToken} from "../src/PropertyToken.sol";
import {RentDistributor} from "../src/RentDistributor.sol";
import {MockUSDC} from "./mocks/MockUSDC.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {Test} from "forge-std/Test.sol";

/// @notice Despliegue común para todos los tests. Usa la MISMA librería que el script de producción
///         (`PropertyDeployment`): timelock, proxies UUPS, cableado y roles reales.
/// @dev - `admin` es el TimelockController. En los tests de lógica de negocio se hace `vm.prank(admin)`
///        para ir al grano; el camino real (multisig → schedule → espera → execute) se prueba en
///        `Governance.t.sol` y en los tests de fork con una Safe real.
///      - Truco con `vm.prank`: afecta SOLO a la siguiente llamada externa, y leer `token.AGENT_ROLE()` como
///        argumento ya es una llamada externa que "consume" el prank. Por eso los roles son constantes aquí.
abstract contract BaseTest is Test {
    uint16 internal constant SPAIN = 724;
    uint16 internal constant MEXICO = 484;
    uint16 internal constant NORTH_KOREA = 408;
    uint256 internal constant ONE_USDC = 1e6;
    uint256 internal constant TIMELOCK_DELAY = 2 days;
    uint256 internal constant MAX_SUPPLY = 1e15;

    bytes32 internal constant DEFAULT_ADMIN_ROLE = 0x00;
    bytes32 internal constant AGENT_ROLE = keccak256("AGENT_ROLE");
    bytes32 internal constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");
    bytes32 internal constant UPGRADER_ROLE = keccak256("UPGRADER_ROLE");
    bytes32 internal constant DEPOSITOR_ROLE = keccak256("DEPOSITOR_ROLE");

    address internal multisig = makeAddr("multisig");
    address internal agent = makeAddr("agent");
    address internal depositor = makeAddr("depositor");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal eve = makeAddr("eve"); // nunca pasa KYC

    /// @dev El TimelockController: único DEFAULT_ADMIN_ROLE y UPGRADER_ROLE tras el despliegue.
    address internal admin;

    PropertyDeployment.Deployment internal deployment;
    TimelockController internal timelock;
    IdentityRegistry internal registry;
    PropertyCompliance internal compliance;
    PropertyToken internal token;
    RentDistributor internal distributor;
    MockUSDC internal usdc;

    function setUp() public virtual {
        // Un timestamp realista: muchos cálculos de caducidad fallan con block.timestamp = 1.
        vm.warp(1_765_000_000);

        usdc = new MockUSDC();
        deployment = _deploySystem(address(usdc));
        timelock = deployment.timelock;
        registry = deployment.registry;
        compliance = deployment.compliance;
        token = deployment.token;
        distributor = deployment.distributor;
        admin = address(timelock);

        vm.label(address(timelock), "TimelockController");
        vm.label(address(registry), "IdentityRegistry");
        vm.label(address(compliance), "PropertyCompliance");
        vm.label(address(token), "PropertyToken");
        vm.label(address(distributor), "RentDistributor");
        vm.label(address(usdc), "USDC");
    }

    function _config(address paymentToken) internal view returns (PropertyDeployment.Config memory cfg) {
        cfg = PropertyDeployment.Config({
            name: "Inmueble Calle Mayor 1",
            symbol: "ICM1",
            decimals: 0,
            multisig: multisig,
            agent: agent,
            depositor: depositor,
            usdc: paymentToken,
            timelockDelay: TIMELOCK_DELAY,
            maxSupply: MAX_SUPPLY,
            maxHolders: 0,
            maxBalancePerInvestor: 0,
            lockupEndsAt: 0
        });
    }

    function _deploySystem(address paymentToken) internal returns (PropertyDeployment.Deployment memory) {
        return PropertyDeployment.deploy(_config(paymentToken), address(this));
    }

    /// @dev Proxies sueltos (fuera del despliegue principal) para tests de configuración.
    function _newRegistry(address admin_) internal returns (IdentityRegistry) {
        address impl = address(new IdentityRegistry());
        return IdentityRegistry(address(new ERC1967Proxy(impl, abi.encodeCall(IdentityRegistry.initialize, (admin_)))));
    }

    function _newCompliance(address admin_) internal returns (PropertyCompliance) {
        address impl = address(new PropertyCompliance());
        return PropertyCompliance(
            address(new ERC1967Proxy(impl, abi.encodeCall(PropertyCompliance.initialize, (admin_, 0, 0, 0))))
        );
    }

    function _newToken(address admin_, IdentityRegistry r, PropertyCompliance c) internal returns (PropertyToken) {
        address impl = address(new PropertyToken());
        return PropertyToken(
            address(new ERC1967Proxy(impl, abi.encodeCall(PropertyToken.initialize, ("Otro", "OTR", 0, admin_, r, c))))
        );
    }

    // ------------------------------------------------------------------
    // Helpers de negocio
    // ------------------------------------------------------------------

    function _register(address wallet) internal {
        _register(wallet, SPAIN);
    }

    function _register(address wallet, uint16 country) internal {
        vm.prank(agent);
        registry.registerIdentity(wallet, country, uint64(vm.getBlockTimestamp() + 365 days));
    }

    function _mint(address to, uint256 amount) internal {
        vm.prank(agent);
        token.mint(to, amount);
    }

    function _depositRent(uint256 amount) internal {
        usdc.mint(depositor, amount);
        vm.startPrank(depositor);
        usdc.approve(address(distributor), amount);
        distributor.depositRent(amount);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // Helpers de gobierno (camino real: multisig → timelock)
    // ------------------------------------------------------------------

    function _schedule(address target, bytes memory data, bytes32 salt) internal {
        vm.prank(multisig);
        timelock.schedule(target, 0, data, bytes32(0), salt, TIMELOCK_DELAY);
    }

    function _execute(address target, bytes memory data, bytes32 salt) internal {
        vm.prank(multisig);
        timelock.execute(target, 0, data, bytes32(0), salt);
    }

    /// @dev Programa, espera el retraso mínimo y ejecuta una operación del timelock.
    function _governance(address target, bytes memory data) internal {
        bytes32 salt = keccak256(abi.encode(target, data, vm.getBlockTimestamp()));
        _schedule(target, data, salt);
        vm.warp(vm.getBlockTimestamp() + TIMELOCK_DELAY);
        _execute(target, data, salt);
    }
}
