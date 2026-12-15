// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {DeployProperty} from "../../script/DeployProperty.s.sol";
import {PropertyDeployment} from "../../script/lib/PropertyDeployment.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {Test} from "forge-std/Test.sol";

/// @notice El script de despliegue se prueba como un contrato más: un error de cableado, de roles o de
///         configuración en producción es tan grave como un bug en la lógica.
/// @dev Requiere `FOUNDRY_PROFILE=upgrades` (el script valida las implementaciones con ffi).
contract DeployPropertyTest is Test {
    bytes32 internal constant DEFAULT_ADMIN_ROLE = 0x00;
    bytes32 internal constant AGENT_ROLE = keccak256("AGENT_ROLE");
    bytes32 internal constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");
    bytes32 internal constant UPGRADER_ROLE = keccak256("UPGRADER_ROLE");
    bytes32 internal constant DEPOSITOR_ROLE = keccak256("DEPOSITOR_ROLE");

    address internal multisig = makeAddr("multisig");
    address internal agent = makeAddr("agent");
    address internal depositor = makeAddr("depositor");

    DeployProperty internal script;

    function setUp() public {
        script = new DeployProperty();
    }

    function _cfg() internal returns (PropertyDeployment.Config memory cfg) {
        cfg = PropertyDeployment.Config({
            name: "Inmueble Calle Mayor 1",
            symbol: "ICM1",
            decimals: 0,
            multisig: multisig,
            agent: agent,
            depositor: depositor,
            usdc: address(new MockUSDC()),
            timelockDelay: 2 days,
            maxSupply: 10_000,
            maxHolders: 150,
            maxBalancePerInvestor: 0,
            lockupEndsAt: 0
        });
    }

    function test_DeployWiresEverythingAndHandsGovernanceToTimelock() public {
        PropertyDeployment.Deployment memory d = script.deploy(_cfg());
        address tl = address(d.timelock);
        address deployer = d.deployer;
        assertTrue(deployer != multisig && deployer != agent);

        // Cableado
        assertEq(address(d.token.identityRegistry()), address(d.registry));
        assertEq(address(d.token.compliance()), address(d.compliance));
        assertEq(address(d.token.rentDistributor()), address(d.distributor));
        assertEq(d.compliance.token(), address(d.token));
        assertEq(address(d.distributor.paymentToken()), d.usdc);
        assertEq(d.compliance.maxHolders(), 150);
        assertEq(d.token.maxSupply(), 10_000);
        assertEq(d.token.version(), "1.0.0");

        // Timelock: retraso, la multisig propone/cancela/ejecuta, sin admin externo
        assertEq(d.timelock.getMinDelay(), 2 days);
        assertTrue(d.timelock.hasRole(d.timelock.PROPOSER_ROLE(), multisig));
        assertTrue(d.timelock.hasRole(d.timelock.CANCELLER_ROLE(), multisig));
        assertTrue(d.timelock.hasRole(d.timelock.EXECUTOR_ROLE(), multisig));
        assertTrue(d.timelock.hasRole(DEFAULT_ADMIN_ROLE, tl), "el timelock se administra a si mismo");
        assertFalse(d.timelock.hasRole(DEFAULT_ADMIN_ROLE, multisig));
        assertFalse(d.timelock.hasRole(DEFAULT_ADMIN_ROLE, deployer));

        // Gobierno de los contratos: admin y upgrades solo vía timelock
        assertTrue(d.registry.hasRole(DEFAULT_ADMIN_ROLE, tl) && d.registry.hasRole(UPGRADER_ROLE, tl));
        assertTrue(d.compliance.hasRole(DEFAULT_ADMIN_ROLE, tl) && d.compliance.hasRole(UPGRADER_ROLE, tl));
        assertTrue(d.token.hasRole(DEFAULT_ADMIN_ROLE, tl) && d.token.hasRole(UPGRADER_ROLE, tl));
        assertTrue(d.distributor.hasRole(DEFAULT_ADMIN_ROLE, tl));
        assertFalse(d.token.hasRole(UPGRADER_ROLE, multisig), "la multisig no actualiza sin timelock");

        // Roles operativos y de emergencia
        assertTrue(d.registry.hasRole(AGENT_ROLE, agent) && d.token.hasRole(AGENT_ROLE, agent));
        assertTrue(d.distributor.hasRole(DEPOSITOR_ROLE, depositor));
        assertTrue(d.token.hasRole(GUARDIAN_ROLE, multisig));
        assertTrue(d.registry.hasRole(GUARDIAN_ROLE, multisig));
        assertTrue(d.distributor.hasRole(GUARDIAN_ROLE, multisig));

        // El deployer no conserva nada
        bytes32[4] memory roles = [DEFAULT_ADMIN_ROLE, UPGRADER_ROLE, AGENT_ROLE, GUARDIAN_ROLE];
        for (uint256 i; i < roles.length; ++i) {
            assertFalse(d.registry.hasRole(roles[i], deployer));
            assertFalse(d.compliance.hasRole(roles[i], deployer));
            assertFalse(d.token.hasRole(roles[i], deployer));
            assertFalse(d.distributor.hasRole(roles[i], deployer));
        }
    }

    function test_RevertWhen_NoUsdcOutsideLocalChain() public {
        PropertyDeployment.Config memory cfg = _cfg();
        cfg.usdc = address(0);
        vm.chainId(137);
        vm.expectRevert(bytes("USDC_ADDRESS es obligatoria fuera de la red local"));
        script.deploy(cfg);
    }

    function test_RevertWhen_ProductionMultisigIsAnEoa() public {
        PropertyDeployment.Config memory cfg = _cfg();
        vm.chainId(137);
        vm.expectRevert(bytes("MULTISIG_ADDRESS debe ser un contrato (Safe), no una EOA"));
        script.deploy(cfg);
    }

    function test_RevertWhen_ProductionTimelockDelayTooShort() public {
        PropertyDeployment.Config memory cfg = _cfg();
        cfg.timelockDelay = 1 hours;
        vm.chainId(137);
        vm.expectRevert(bytes("TIMELOCK_DELAY demasiado corto para produccion"));
        script.deploy(cfg);
    }

    function test_ProductionChecksPassWithContractMultisig() public {
        PropertyDeployment.Config memory cfg = _cfg();
        // Cualquier contrato sirve para la comprobación de "no es una EOA"; en fork se usa una Safe real.
        cfg.multisig = address(new TimelockController(0, new address[](0), new address[](0), address(this)));
        vm.chainId(137);
        PropertyDeployment.Deployment memory d = script.deploy(cfg);
        assertTrue(d.token.hasRole(GUARDIAN_ROLE, cfg.multisig));
    }

    function test_RevertWhen_ProductionWithoutMaxSupply() public {
        PropertyDeployment.Config memory cfg = _cfg();
        cfg.multisig = address(new TimelockController(0, new address[](0), new address[](0), address(this)));
        cfg.maxSupply = 0;
        vm.chainId(137);
        vm.expectRevert(bytes("MAX_SUPPLY es obligatorio fuera de la red local"));
        script.deploy(cfg);
    }
}
