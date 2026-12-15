// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {BaseTest} from "../BaseTest.sol";
import {PropertyTokenV2} from "../mocks/PropertyTokenV2.sol";
import {PropertyHandler} from "./handlers/PropertyHandler.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";

/// @notice Propiedades que deben cumplirse SIEMPRE, sea cual sea la secuencia de operaciones, incluidas
///         actualizaciones del token (V1 ↔ V2) y pausas en mitad de la secuencia.
///         Forge llama al handler con secuencias aleatorias y comprueba cada `invariant_*` tras cada paso.
contract PropertyInvariantTest is StdInvariant, BaseTest {
    PropertyHandler internal handler;
    address[] internal actors;
    address internal v2Implementation;

    function setUp() public override {
        super.setUp();

        for (uint256 i; i < 5; ++i) {
            address actor = makeAddr(string.concat("investor", vm.toString(i)));
            // KYC largo: los upgrades avanzan el reloj (retraso del timelock) dentro de cada secuencia.
            vm.prank(agent);
            registry.registerIdentity(actor, SPAIN, uint64(vm.getBlockTimestamp() + 3650 days));
            actors.push(actor);
        }

        v2Implementation = address(new PropertyTokenV2());
        handler = new PropertyHandler(
            PropertyHandler.Context({
                token: token,
                distributor: distributor,
                usdc: usdc,
                timelock: timelock,
                multisig: multisig,
                agent: agent,
                depositor: depositor,
                v1Implementation: deployment.tokenImplementation,
                v2Implementation: v2Implementation
            }),
            actors
        );
        targetContract(address(handler));
    }

    // ------------------------------------------------------------------
    // Contabilidad de rentas
    // ------------------------------------------------------------------

    /// @dev El USDC del contrato es lo depositado menos lo cobrado, más el excedente recibido por transferencia
    ///      directa (que nunca se pierde: `surplusBalance` lo expone y `distributeSurplus` lo reparte).
    function invariant_UsdcBalanceMatchesAccounting() public view {
        assertEq(
            usdc.balanceOf(address(distributor)),
            distributor.totalDeposited() - distributor.totalClaimed() + distributor.surplusBalance()
        );
        assertGe(usdc.balanceOf(address(distributor)), distributor.totalDeposited() - distributor.totalClaimed());
    }

    /// @dev Solvencia: el contrato siempre puede pagar todo lo que debe a la vez.
    function invariant_DistributorIsSolvent() public view {
        assertGe(usdc.balanceOf(address(distributor)), _sumClaimable());
    }

    /// @dev Lo que queda sin asignar por redondeo es como mucho 1 unidad (0,000001 USDC) por inversor.
    function invariant_RoundingDustIsBounded() public view {
        uint256 unassigned = distributor.totalDeposited() - distributor.totalClaimed() - _sumClaimable();
        // El excedente aún no repartido no cuenta como polvo de redondeo.
        assertLe(unassigned, actors.length);
    }

    // ------------------------------------------------------------------
    // Token y compliance
    // ------------------------------------------------------------------

    /// @dev La suma de balances es el supply total.
    function invariant_BalancesSumToTotalSupply() public view {
        uint256 sum;
        for (uint256 i; i < actors.length; ++i) {
            sum += token.balanceOf(actors[i]);
        }
        assertEq(sum, token.totalSupply());
    }

    /// @dev El contador de titulares del compliance coincide con la realidad.
    function invariant_HolderCountIsAccurate() public view {
        uint256 holders;
        for (uint256 i; i < actors.length; ++i) {
            if (token.balanceOf(actors[i]) > 0) ++holders;
        }
        assertEq(compliance.holderCount(), holders);
    }

    /// @dev El supply nunca supera el tope de participaciones de la SPV.
    function invariant_SupplyNeverExceedsCap() public view {
        assertLe(token.totalSupply(), token.maxSupply());
    }

    /// @dev Nunca hay más tokens congelados que balance.
    function invariant_FrozenTokensNeverExceedBalance() public view {
        for (uint256 i; i < actors.length; ++i) {
            assertLe(token.getFrozenTokens(actors[i]), token.balanceOf(actors[i]));
        }
    }

    // ------------------------------------------------------------------
    // Gobierno
    // ------------------------------------------------------------------

    /// @dev El proxy solo apunta a implementaciones aprobadas por el timelock.
    function invariant_ImplementationIsApproved() public view {
        address impl = address(uint160(uint256(vm.load(address(token), ERC1967Utils.IMPLEMENTATION_SLOT))));
        assertTrue(impl == deployment.tokenImplementation || impl == v2Implementation);
    }

    /// @dev Ninguna secuencia de operaciones concede privilegios de admin o de upgrade a nadie salvo al timelock.
    function invariant_OnlyTimelockHoldsAdminAndUpgrade() public view {
        address[4] memory others = [multisig, agent, depositor, address(this)];
        for (uint256 i; i < others.length; ++i) {
            assertFalse(token.hasRole(DEFAULT_ADMIN_ROLE, others[i]));
            assertFalse(token.hasRole(UPGRADER_ROLE, others[i]));
        }
        for (uint256 i; i < actors.length; ++i) {
            assertFalse(token.hasRole(DEFAULT_ADMIN_ROLE, actors[i]));
            assertFalse(token.hasRole(UPGRADER_ROLE, actors[i]));
            assertFalse(token.hasRole(AGENT_ROLE, actors[i]));
        }
        assertTrue(token.hasRole(UPGRADER_ROLE, address(timelock)));
    }

    function _sumClaimable() internal view returns (uint256 sum) {
        for (uint256 i; i < actors.length; ++i) {
            sum += distributor.claimable(actors[i]);
        }
    }
}
