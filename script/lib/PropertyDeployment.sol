// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IdentityRegistry} from "../../src/IdentityRegistry.sol";
import {PropertyCompliance} from "../../src/PropertyCompliance.sol";
import {PropertyToken} from "../../src/PropertyToken.sol";
import {RentDistributor} from "../../src/RentDistributor.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title PropertyDeployment
/// @notice Despliegue completo del sistema, compartido por el script de producción y por los tests
///         (así los tests ejercitan exactamente el mismo cableado y la misma asignación de roles).
/// @dev Modelo de gobierno resultante:
///
///        Safe multisig ──propone/ejecuta──▶ TimelockController (retraso mínimo) ──▶ DEFAULT_ADMIN_ROLE
///             │                                                                    UPGRADER_ROLE
///             └──directo (sin retraso)──▶ GUARDIAN_ROLE: pausar, retirar el rol a un agente comprometido
///        Agente (KYC/operaciones) ──▶ AGENT_ROLE        Depositante (SPV) ──▶ DEPOSITOR_ROLE
///
///      - El timelock no tiene admin externo (admin = address(0)): solo se administra a sí mismo mediante
///        operaciones que también pasan por el retraso.
///      - Los proxies se inicializan en el mismo constructor (ERC1967Proxy con datos de init): no existe una
///        ventana en la que un atacante pueda llamar a `initialize` antes que nosotros.
///      - El deployer solo es admin durante el cableado y al final renuncia a todos sus roles.
library PropertyDeployment {
    bytes32 internal constant DEFAULT_ADMIN_ROLE = 0x00;
    bytes32 internal constant AGENT_ROLE = keccak256("AGENT_ROLE");
    bytes32 internal constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");
    bytes32 internal constant UPGRADER_ROLE = keccak256("UPGRADER_ROLE");
    bytes32 internal constant DEPOSITOR_ROLE = keccak256("DEPOSITOR_ROLE");

    struct Config {
        string name;
        string symbol;
        uint8 decimals;
        address multisig; // Safe: proponente/ejecutor del timelock y guardián
        address agent;
        address depositor;
        address usdc;
        uint256 timelockDelay;
        uint256 maxSupply; // participaciones totales de la SPV
        uint256 maxHolders;
        uint256 maxBalancePerInvestor;
        uint64 lockupEndsAt;
    }

    struct Deployment {
        TimelockController timelock;
        IdentityRegistry registry;
        PropertyCompliance compliance;
        PropertyToken token;
        RentDistributor distributor;
        address registryImplementation;
        address complianceImplementation;
        address tokenImplementation;
        address usdc;
        address deployer;
    }

    error ZeroAddress();

    /// @param deployer Cuenta que ejecuta las llamadas (el broadcaster en un script, el contrato de test en tests).
    function deploy(Config memory cfg, address deployer) internal returns (Deployment memory d) {
        if (cfg.multisig == address(0) || cfg.agent == address(0) || cfg.depositor == address(0)) {
            revert ZeroAddress();
        }
        if (cfg.usdc == address(0)) revert ZeroAddress();
        d.deployer = deployer;
        d.usdc = cfg.usdc;

        // 1. Timelock: la multisig propone, cancela y ejecuta; nadie más tiene control.
        address[] memory governors = new address[](1);
        governors[0] = cfg.multisig;
        d.timelock = new TimelockController(cfg.timelockDelay, governors, governors, address(0));

        // 2. Implementaciones + proxies inicializados de forma atómica (deployer = admin temporal).
        d.registryImplementation = address(new IdentityRegistry());
        d.registry = IdentityRegistry(
            address(new ERC1967Proxy(d.registryImplementation, abi.encodeCall(IdentityRegistry.initialize, (deployer))))
        );

        d.complianceImplementation = address(new PropertyCompliance());
        d.compliance = PropertyCompliance(
            address(
                new ERC1967Proxy(
                    d.complianceImplementation,
                    abi.encodeCall(
                        PropertyCompliance.initialize,
                        (deployer, cfg.maxHolders, cfg.maxBalancePerInvestor, cfg.lockupEndsAt)
                    )
                )
            )
        );

        d.tokenImplementation = address(new PropertyToken());
        d.token = PropertyToken(
            address(
                new ERC1967Proxy(
                    d.tokenImplementation,
                    abi.encodeCall(
                        PropertyToken.initialize,
                        (cfg.name, cfg.symbol, cfg.decimals, deployer, d.registry, d.compliance)
                    )
                )
            )
        );

        // 3. Cableado y límite de emisión
        d.compliance.bindToken(address(d.token));
        d.token.setMaxSupply(cfg.maxSupply);
        d.distributor = new RentDistributor(deployer, d.token, IERC20(cfg.usdc));
        d.token.setRentDistributor(d.distributor);

        // 4. Roles operativos
        d.registry.grantRole(AGENT_ROLE, cfg.agent);
        d.token.grantRole(AGENT_ROLE, cfg.agent);
        d.distributor.grantRole(DEPOSITOR_ROLE, cfg.depositor);

        d.registry.grantRole(GUARDIAN_ROLE, cfg.multisig);
        d.token.grantRole(GUARDIAN_ROLE, cfg.multisig);
        d.distributor.grantRole(GUARDIAN_ROLE, cfg.multisig);

        // 5. Gobierno: upgrades y administración solo a través del timelock.
        address timelock = address(d.timelock);
        d.registry.grantRole(UPGRADER_ROLE, timelock);
        d.compliance.grantRole(UPGRADER_ROLE, timelock);
        d.token.grantRole(UPGRADER_ROLE, timelock);

        d.registry.grantRole(DEFAULT_ADMIN_ROLE, timelock);
        d.compliance.grantRole(DEFAULT_ADMIN_ROLE, timelock);
        d.token.grantRole(DEFAULT_ADMIN_ROLE, timelock);
        d.distributor.grantRole(DEFAULT_ADMIN_ROLE, timelock);

        // 6. El deployer renuncia: ninguna clave "caliente" conserva privilegios.
        d.registry.renounceRole(DEFAULT_ADMIN_ROLE, deployer);
        d.compliance.renounceRole(DEFAULT_ADMIN_ROLE, deployer);
        d.token.renounceRole(DEFAULT_ADMIN_ROLE, deployer);
        d.distributor.renounceRole(DEFAULT_ADMIN_ROLE, deployer);
    }
}
