# Casos de uso para tokens y smart contracts

Catálogo de aplicaciones de la tokenización con smart contracts, con el estándar que encaja en cada caso. La mayoría de los casos que dan derecho a rentas, beneficios o participación son **valores** (securities) y requieren KYC/AML y cumplir la normativa de cada país (MiCA y la normativa de valores en la UE, SEC en EE. UU., el regulador local en LATAM).

Leyenda de complejidad: 🟢 baja · 🟡 media · 🔴 alta

## Real estate

| # | Idea | Cómo funciona | Estándares | Complejidad |
|---|---|---|---|---|
| 1 | **Propiedad fraccionada** *(implementado en este repo)* | Una SPV tiene el inmueble y emite N tokens. Los inversores con KYC reciben el alquiler en USDC de forma proporcional, retirándolo cuando quieren (*pull payment*) | ERC-3643, ERC-20 | 🟡 |
| 2 | **Crowdfunding de promoción** | Los fondos quedan en escrow y se liberan por hitos (licencia, estructura, final de obra) validados por un oráculo o una multisig de verificadores. Si no se llega al mínimo, reembolso automático | ERC-20, escrow propio | 🟡 |
| 3 | **Fianzas de alquiler en escrow** | La fianza queda bloqueada en el contrato y se libera con la firma de ambas partes o de un árbitro. Puede generar rendimiento mientras tanto | Escrow, ERC-4626 | 🟢 |
| 4 | **Mercado secundario de participaciones** | Compraventa entre inversores verificados, con lock-up y límites configurables | ERC-3643 + order book o AMM permisionado | 🔴 |
| 5 | **Préstamo P2P con garantía tokenizada** | El token de la propiedad queda como colateral de un préstamo en stablecoin | ERC-3643, oráculo de valoración | 🔴 |

## Funding de capital

| # | Idea | Cómo funciona | Estándares | Complejidad |
|---|---|---|---|---|
| 6 | **Equity tokenizado / SAFE on-chain** | Cap table auditable, vesting de fundadores con *cliff* y derechos de voto | ERC-3643, ERC-20Votes, VestingWallet | 🟡 |
| 7 | **Revenue-sharing tokens** | La empresa comparte un % de su facturación con los holders, distribuido en stablecoin | Mismo distribuidor que el caso 1 | 🟢 |
| 8 | **Bonos o deuda tokenizada** | Cupón periódico y amortización al vencimiento | ERC-3643, contrato de cupones | 🟡 |
| 9 | **Factoring de facturas** | Una pyme tokeniza facturas por cobrar y los inversores las adelantan con descuento | ERC-721/1155 por factura | 🟡 |
| 10 | **Club de inversión / DAO** | Tesorería común en una Safe, con propuestas y votación on-chain | OpenZeppelin Governor + Timelock | 🟡 |
| 11 | **Vault de inversión** | Los depositantes reciben *shares* y un gestor invierte en una estrategia (p. ej. bonos del Tesoro tokenizados) | ERC-4626 | 🟡 |

## Otros sectores

| # | Idea | Cómo funciona | Estándares | Complejidad |
|---|---|---|---|---|
| 12 | **Financiación agrícola** | Tokens contra una cosecha futura, liquidados al venderla | ERC-20 / ERC-1155 | 🟡 |
| 13 | **Comunidades energéticas** | Financiar placas solares compartidas y repartir el ahorro o la venta de energía | Distribuidor del caso 1 + oráculo de producción | 🟡 |
| 14 | **Royalties de música o contenido** | Los fans compran un % de los derechos y cobran automáticamente | ERC-20 + distribuidor, ERC-2981 | 🟢 |
| 15 | **Ticketing con NFTs** | Entradas anti-reventa, con royalties en la reventa y validación en la puerta | ERC-721 | 🟢 |
| 16 | **Fidelización multi-comercio** | Puntos canjeables entre comercios asociados | ERC-20 | 🟢 |
| 17 | **Créditos de carbono / trazabilidad** | Certificados tokenizados que se queman (*retire*) al compensar | ERC-1155 | 🟡 |
| 18 | **Pagos en streaming** | Nómina o subvenciones liberadas por segundo | Vesting lineal | 🟢 |
| 19 | **Seguro paramétrico** | Pago automático cuando un oráculo informa de un evento (lluvia, retraso de un vuelo) | Chainlink / oráculo propio | 🔴 |

## Siguientes pasos naturales desde este repo

- **Caso 2 (crowdfunding por hitos)**: reutiliza el `IdentityRegistry` y el `PropertyToken`; la emisión pasa a depender de que se alcance el objetivo.
- **Caso 7 (revenue-sharing)**: el `RentDistributor` sirve tal cual; solo cambia el origen de los fondos.
- **Caso 4 (mercado secundario)**: requiere un contrato de órdenes que respete las reglas de `PropertyCompliance`.
