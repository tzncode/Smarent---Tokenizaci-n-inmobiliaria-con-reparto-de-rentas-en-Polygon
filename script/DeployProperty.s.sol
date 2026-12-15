// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {MockUSDC} from "../test/mocks/MockUSDC.sol";
import {PropertyDeployment} from "./lib/PropertyDeployment.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {Script, console} from "forge-std/Script.sol";
import {Options} from "openzeppelin-foundry-upgrades/Options.sol";
import {Upgrades} from "openzeppelin-foundry-upgrades/Upgrades.sol";

/// @notice Despliega el sistema completo: TimelockController, tres proxies UUPS (registro, compliance, token)
///         y el distribuidor de rentas, y deja el gobierno en manos de la multisig a través del timelock.
/// @dev Antes de desplegar valida las implementaciones con el plugin de OpenZeppelin (constructores, immutables,
///      delegatecall/selfdestruct, inicializadores...). Requiere el perfil `upgrades` (ffi):
///
///        forge clean && FOUNDRY_PROFILE=upgrades forge build
///        FOUNDRY_PROFILE=upgrades forge script script/DeployProperty.s.sol --rpc-url amoy --account deployer
///        FOUNDRY_PROFILE=upgrades forge script script/DeployProperty.s.sol --rpc-url amoy --account deployer --broadcast --verify
///
///      Variables de entorno (ver .env.example):
///        TOKEN_NAME, TOKEN_SYMBOL, TOKEN_DECIMALS
///        MULTISIG_ADDRESS        Safe: propone/ejecuta en el timelock y es guardián
///        AGENT_ADDRESS, RENT_DEPOSITOR_ADDRESS
///        USDC_ADDRESS            obligatoria fuera de la red local
///        TIMELOCK_DELAY          segundos (por defecto 2 días; mínimo 1 día fuera de la red local)
///        MAX_SUPPLY              participaciones totales (obligatoria fuera de la red local)
///        MAX_HOLDERS, MAX_BALANCE_PER_INVESTOR, LOCKUP_ENDS_AT
///      En la red local, las direcciones vacías toman el valor del deployer.
contract DeployProperty is Script {
    uint256 internal constant LOCAL_CHAIN_ID = 31_337;
    uint256 internal constant DEFAULT_TIMELOCK_DELAY = 2 days;
    uint256 internal constant MIN_PRODUCTION_DELAY = 1 days;

    function run() external returns (PropertyDeployment.Deployment memory) {
        return deploy(_loadConfig());
    }

    /// @notice Despliega con una configuración explícita (los tests la usan sin depender de variables de entorno).
    function deploy(PropertyDeployment.Config memory cfg) public returns (PropertyDeployment.Deployment memory d) {
        _validateImplementations();

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();

        if (block.chainid == LOCAL_CHAIN_ID) {
            if (cfg.maxSupply == 0) cfg.maxSupply = 1_000_000;
            if (cfg.multisig == address(0)) cfg.multisig = deployer;
            if (cfg.agent == address(0)) cfg.agent = deployer;
            if (cfg.depositor == address(0)) cfg.depositor = deployer;
        }
        if (cfg.usdc == address(0)) {
            require(block.chainid == LOCAL_CHAIN_ID, "USDC_ADDRESS es obligatoria fuera de la red local");
            cfg.usdc = address(new MockUSDC());
        }
        if (block.chainid != LOCAL_CHAIN_ID) _checkProductionSafety(cfg, deployer);

        d = PropertyDeployment.deploy(cfg, deployer);
        vm.stopBroadcast();

        _log(d, cfg);
    }

    /// @dev Validación de seguridad de upgrades de OpenZeppelin para cada implementación.
    function _validateImplementations() internal {
        Options memory opts;
        Upgrades.validateImplementation("IdentityRegistry.sol", opts);
        Upgrades.validateImplementation("PropertyCompliance.sol", opts);
        Upgrades.validateImplementation("PropertyToken.sol", opts);
    }

    /// @dev Barreras que impiden un despliegue de producción mal configurado.
    function _checkProductionSafety(PropertyDeployment.Config memory cfg, address deployer) internal view {
        require(cfg.timelockDelay >= MIN_PRODUCTION_DELAY, "TIMELOCK_DELAY demasiado corto para produccion");
        require(cfg.maxSupply > 0, "MAX_SUPPLY es obligatorio fuera de la red local");
        require(cfg.multisig != address(0) && cfg.agent != address(0) && cfg.depositor != address(0), "Faltan roles");
        require(cfg.multisig.code.length > 0, "MULTISIG_ADDRESS debe ser un contrato (Safe), no una EOA");
        require(cfg.multisig != deployer, "La multisig no puede ser el deployer");
        require(cfg.agent != deployer, "El agente no puede ser el deployer");
    }

    function _loadConfig() internal view returns (PropertyDeployment.Config memory cfg) {
        cfg.name = vm.envOr("TOKEN_NAME", string("Property Share"));
        cfg.symbol = vm.envOr("TOKEN_SYMBOL", string("PSH"));
        // SafeCast revierte si el valor no cabe (un cast directo truncaría en silencio: 256 → 0).
        cfg.decimals = SafeCast.toUint8(vm.envOr("TOKEN_DECIMALS", uint256(0)));
        cfg.multisig = vm.envOr("MULTISIG_ADDRESS", address(0));
        cfg.agent = vm.envOr("AGENT_ADDRESS", address(0));
        cfg.depositor = vm.envOr("RENT_DEPOSITOR_ADDRESS", address(0));
        cfg.usdc = vm.envOr("USDC_ADDRESS", address(0));
        cfg.timelockDelay = vm.envOr("TIMELOCK_DELAY", DEFAULT_TIMELOCK_DELAY);
        cfg.maxHolders = vm.envOr("MAX_HOLDERS", uint256(0));
        cfg.maxBalancePerInvestor = vm.envOr("MAX_BALANCE_PER_INVESTOR", uint256(0));
        cfg.lockupEndsAt = SafeCast.toUint64(vm.envOr("LOCKUP_ENDS_AT", uint256(0)));
        cfg.maxSupply = vm.envOr("MAX_SUPPLY", uint256(0));
    }

    function _log(PropertyDeployment.Deployment memory d, PropertyDeployment.Config memory cfg) internal view {
        console.log("Chain id:                 ", block.chainid);
        console.log("Deployer (sin roles):     ", d.deployer);
        console.log("Multisig (Safe):          ", cfg.multisig);
        console.log("Agent:                    ", cfg.agent);
        console.log("Rent depositor:           ", cfg.depositor);
        console.log("USDC:                     ", d.usdc);
        console.log("TimelockController:       ", address(d.timelock));
        console.log("  min delay (s):          ", cfg.timelockDelay);
        console.log("IdentityRegistry (proxy): ", address(d.registry));
        console.log("  implementation:         ", d.registryImplementation);
        console.log("PropertyCompliance(proxy):", address(d.compliance));
        console.log("  implementation:         ", d.complianceImplementation);
        console.log("PropertyToken (proxy):    ", address(d.token));
        console.log("  max supply:             ", cfg.maxSupply);
        console.log("  implementation:         ", d.tokenImplementation);
        console.log("RentDistributor:          ", address(d.distributor));
    }
}
