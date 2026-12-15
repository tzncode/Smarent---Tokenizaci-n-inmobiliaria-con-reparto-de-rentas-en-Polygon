# Arquitectura

Sistema para tokenizar un inmueble que pertenece a una SPV (sociedad vehículo). Cada token es una participación de la propiedad. Los inversores verificados (KYC) reciben el alquiler en USDC en proporción a sus tokens y lo retiran cuando quieren.

## Visión general

```mermaid
flowchart LR
    subgraph Off-chain
        KYC[Proveedor KYC]
        SPV[SPV / gestor del inmueble]
        INV[Inversor]
    end

    subgraph On-chain [Polygon PoS]
        REG[IdentityRegistry<br/>¿quién puede tener tokens?]
        COMP[PropertyCompliance<br/>¿cumple las reglas?]
        TOK[PropertyToken<br/>participaciones ERC-20]
        DIST[RentDistributor<br/>reparto del alquiler]
        USDC[(USDC)]
    end

    KYC -- registerIdentity --> REG
    SPV -- mint --> TOK
    SPV -- depositRent --> DIST
    INV -- transfer --> TOK
    INV -- claim --> DIST

    TOK -- isVerified --> REG
    TOK -- detectTransferRestriction / hooks --> COMP
    COMP -- investorCountry --> REG
    TOK -- updateAccounts antes de mover balances --> DIST
    DIST -- isVerified / isFrozen --> TOK
    USDC <--> DIST
```

| Contrato | Responsabilidad | Estado que guarda | ¿Actualizable? |
|---|---|---|---|
| [`IdentityRegistry`](../src/IdentityRegistry.sol) | Lista blanca de inversores con KYC vigente | País (ISO 3166 numérico) y caducidad del KYC por wallet | Sí (UUPS) |
| [`PropertyCompliance`](../src/PropertyCompliance.sol) | Reglas de la oferta: máximo de titulares, máximo por inversor, lock-up, países bloqueados | Parámetros y número de titulares | Sí (UUPS) |
| [`PropertyToken`](../src/PropertyToken.sol) | Token ERC-20 permisionado (inspirado en ERC-3643) con acciones de agente | Balances, congelaciones, tope de emisión | Sí (UUPS) |
| [`RentDistributor`](../src/RentDistributor.sol) | Reparte el USDC del alquiler en proporción a los tokens (*pull payment*) | Acumulador de renta por token y lo devengado por cuenta | **No**, a propósito |
| `TimelockController` (OpenZeppelin) | Impone un retraso a toda acción de gobierno | Operaciones programadas | No |

**Separación de responsabilidades**: cada contrato hace una sola cosa. Así se puede cambiar el proveedor de KYC (`setIdentityRegistry`) sin tocar el token, y cada pieza se prueba por separado.

## Gobierno: multisig + timelock + guardián

```mermaid
flowchart LR
    SAFE[Safe multisig<br/>p. ej. 3 de 5]
    TL[TimelockController<br/>retraso mínimo ≥ 1 día]
    SAFE -- schedule / execute / cancel --> TL
    TL -- DEFAULT_ADMIN_ROLE + UPGRADER_ROLE --> P[Proxies:<br/>Registry · Compliance · Token]
    TL -- DEFAULT_ADMIN_ROLE --> D[RentDistributor]
    SAFE -- GUARDIAN_ROLE directo, sin retraso --> P
    SAFE -- GUARDIAN_ROLE --> D
```

- **Todo lo que concede poder o cambia lógica pasa por el timelock**: upgrades, roles, reglas de compliance, cambio de registro y tope de emisión. La multisig programa la operación, esta queda visible on-chain durante el retraso (inversores y monitorización pueden verla) y después se ejecuta. Durante ese tiempo se puede cancelar.
- **Lo que solo quita poder es inmediato** (guardián): pausar el token o el distribuidor y retirar `AGENT_ROLE` a un agente comprometido. El guardián **no puede conceder** nada.
- El timelock **no tiene admin externo**: cambiar su propio retraso también pasa por el retraso.
- El deployer es admin solo durante el despliegue y al final **renuncia** a todo (verificado por tests).

## Roles

Todos los contratos usan `AccessControl` de OpenZeppelin: permisos por rol, no un único `owner`.

| Rol | Contratos | Quién lo tiene | Qué puede hacer |
|---|---|---|---|
| `DEFAULT_ADMIN_ROLE` | todos | **TimelockController** | Asignar y revocar roles, cambiar las reglas de compliance, cambiar el registro, `setMaxSupply`, conectar el distribuidor |
| `UPGRADER_ROLE` | Registry, Compliance, Token | **TimelockController** | Cambiar la implementación (`upgradeToAndCall`) |
| `GUARDIAN_ROLE` | Registry, Token, Distributor | **Safe multisig** (directo) | Pausar/despausar; `emergencyRevokeAgent` |
| `AGENT_ROLE` | Registry, Token | Operador de cumplimiento (idealmente otra Safe) | Altas y bajas de KYC, emitir (≤ `maxSupply`), quemar, pausar, congelar, forzar transferencias, recuperar wallets |
| `DEPOSITOR_ROLE` | RentDistributor | Wallet operativa de la SPV | Depositar el alquiler; repartir el excedente |
| *(sin rol)* | — | Inversores | `transfer`, `approve`, `claim` |

> **Centralización**: el agente tiene mucho poder (puede mover tokens de cualquiera). Es lo que exige la regulación de valores (órdenes judiciales, herencias, pérdida de claves). Por eso está acotado: no puede emitir por encima de `maxSupply`, el guardián puede revocarlo al instante y cada acción emite un evento.

## Actualizaciones (UUPS)

```mermaid
flowchart LR
    U[Inversor / dApp] --> PX[Proxy ERC-1967<br/>dirección fija + estado]
    PX -- delegatecall --> V1[Implementación V1<br/>solo lógica]
    PX -. tras upgrade .-> V2[Implementación V2]
```

- **Proxy ERC-1967**: guarda el estado y la dirección de la implementación en un slot estándar. Los inversores siempre usan la misma dirección.
- **UUPS** (ERC-1822): la función de upgrade vive en la implementación (`upgradeToAndCall`), protegida por `UPGRADER_ROLE`. Frente al patrón Transparent no hay colisión de selectores, y el proxy es mínimo y barato. Además, `upgradeToAndCall` verifica que la nueva implementación sea UUPS, así que no se puede dejar el proxy inutilizado por error.
- **Implementaciones bloqueadas**: el constructor llama a `_disableInitializers()`, de modo que nadie puede inicializar ni controlar el contrato de lógica.
- **Inicialización atómica**: cada proxy se crea con los datos de `initialize` en su constructor, sin ninguna ventana para adelantarse.
- **Almacenamiento ERC-7201**: cada contrato guarda su estado en un `struct` ubicado en un slot derivado de un nombre (`rwa.storage.PropertyToken`). Una versión nueva añade campos al final del struct o un struct nuevo con otro nombre, y nunca pisa datos existentes. No hay variables `immutable` en los contratos actualizables.
- **Versiones nuevas**: inicializan su estado con `reinitializer(N)` en el mismo `upgradeToAndCall`, restringido al admin. Cada versión expone `version()`.
- **Validación automática**: el plugin de OpenZeppelin (`upgrades-core`) comprueba cada implementación y la compatibilidad de layout con la versión anterior (anotación `@custom:oz-upgrades-from`). Ver [DESPLIEGUE.md](DESPLIEGUE.md#7-actualizar-un-contrato-upgrade).

**Por qué el `RentDistributor` no es actualizable**: custodia el USDC de los inversores. Que nadie (ni la multisig) pueda cambiar su lógica ni retirar ese saldo es una garantía para el inversor. Ante un incidente, el guardián puede pausar depósitos y cobros (los hooks del token nunca se pausan). Si hubiera un bug, la migración consistiría en un upgrade del token para conectar un distribuidor nuevo.

> **Regla para futuras versiones del token**: todo movimiento de balance debe seguir pasando por `_update` y respetar el orden de los hooks (distribuidor antes, compliance después). Los tests de invariantes ejecutan upgrades en mitad de secuencias aleatorias para detectar cualquier ruptura.

## Flujos

### 1. Alta de un inversor

1. El inversor pasa KYC/AML off-chain con el proveedor.
2. El agente llama a `IdentityRegistry.registerIdentity(wallet, país, caducidad)`.
3. No se guarda ningún dato personal on-chain: solo el código de país y una fecha.

### 2. Emisión (mint)

`PropertyToken.mint(to, amount)`, solo con `AGENT_ROLE`:

1. `to` debe estar verificado.
2. El nuevo supply no puede superar `maxSupply` (participaciones de la SPV; solo el timelock lo cambia).
3. `PropertyCompliance.detectTransferRestriction(0x0, to, amount)` debe devolver 0. Durante el lock-up la emisión sí está permitida.
4. `_mint`, que pasa por `_update` (ver más abajo).

### 3. Transferencia entre inversores

`transfer` / `transferFrom` llaman primero a `_checkTransfer`, que comprueba en este orden:

| Comprobación | Error si falla |
|---|---|
| Token no pausado | `EnforcedPause` |
| Emisor y receptor no congelados | `WalletIsFrozen(wallet)` |
| Balance libre (no congelado) suficiente | `InsufficientUnfrozenBalance` |
| Receptor con KYC vigente | `RecipientNotVerified(wallet)` |
| Reglas de compliance | `TransferNotCompliant(código)` |

Códigos de compliance (estilo ERC-1404): `1` lock-up activo · `2` país bloqueado · `3` máximo por inversor · `4` máximo de titulares.

### 4. El hook `_update`: el corazón del sistema

En OpenZeppelin v5 **todo** movimiento de balance (mint, burn, transfer, forcedTransfer) pasa por `_update`. El token lo sobrescribe:

```solidity
function _update(address from, address to, uint256 value) internal override {
    rentDistributor.updateAccounts(from, to);  // 1. ANTES: liquida la renta con el balance antiguo
    super._update(from, to, value);            // 2. mueve balances
    compliance.transferred(from, to, value);   // 3. DESPUÉS: actualiza el número de titulares
}
```

El orden importa:
- El distribuidor necesita el balance **anterior** para calcular lo que cada uno ganó hasta ese momento.
- El compliance necesita el balance **posterior** para saber si alguien acaba de entrar (balance == lo recibido) o de salir (balance == 0).

### 5. Reparto del alquiler (acumulador por token)

Recorrer todos los inversores en cada depósito sería caro y fallaría con muchos titulares (límite de gas). Se usa el algoritmo de **acumulador**, el mismo de los contratos de *staking rewards*:

```
depositRent(R):   rentPerToken += R × 1e18 / totalSupply
pendiente(c)    = balance(c) × (rentPerToken − rentPerTokenPaid[c]) / 1e18
```

Cada vez que cambia el balance de una cuenta, primero se "liquida" su pendiente y se guarda `rentPerTokenPaid[c] = rentPerToken`. Todo cuesta **O(1)**, haya 10 o 10.000 inversores.

**Ejemplo** (1.000 tokens: Ana 600, Luis 400):

| Paso | rentPerToken | Ana devengado | Luis devengado | Carol devengado |
|---|---|---|---|---|
| Depósito 1.000 USDC | 1 USDC/token | 600 | 400 | 0 |
| Ana transfiere 600 a Carol → se liquida antes de mover | 1 | 600 (guardado) | 400 | 0 (empieza en 1) |
| Depósito 1.000 USDC | 2 USDC/token | 600 | 800 | 600 × (2−1) = 600 |

Ana conserva lo ganado mientras era titular, y Carol solo cobra desde que compró.

**Redondeo**: las divisiones enteras redondean hacia abajo, así que el contrato **nunca paga de más**. Para no perder dinero:
- El resto de cada depósito (`_depositRemainder`) se suma al siguiente.
- Lo devengado se guarda escalado ×1e18 (`_accruedScaled`), y la fracción que no llega a una unidad de USDC se conserva para el siguiente `claim`.
- Como máximo puede quedar 1 unidad mínima (0,000001 USDC) sin asignar por inversor. Lo verifica el test de invariantes `invariant_RoundingDustIsBounded`.

### 6. Cobro (`claim`)

Patrón **pull payment**: el contrato nunca envía fondos por iniciativa propia; cada inversor los retira. Ventajas:
- Si una wallet no puede recibir, no bloquea a las demás.
- No hay bucles sobre inversores.
- Se minimiza la superficie de reentrancy.

`claim()` exige KYC vigente y wallet no congelada (no se pagan fondos a wallets no autorizadas, por AML). Lo devengado **no se pierde**: si el KYC caduca, el inversor cobra al renovarlo.

Con USDC hay un caso extra: Circle puede poner una dirección en su lista negra. Gracias al *pull payment*, si bloquea a un inversor solo falla el cobro de ese inversor (verificado en un fork de Polygon con el USDC real).

**USDC enviado por error**: si alguien transfiere USDC directamente al contrato, sin `depositRent`, no se pierde. `surplusBalance()` lo muestra y el depositante lo reparte como renta con `distributeSurplus()`.

### 7. Recuperación de una wallet perdida

`recoveryAddress(lost, new)`, solo con `AGENT_ROLE`:
1. El agente verifica off-chain que ambas wallets son del mismo inversor y registra la nueva.
2. Se mueven todos los tokens, se mantienen las congelaciones y se migran las rentas pendientes de cobro.

## Decisiones de diseño

| Decisión | Motivo |
|---|---|
| `decimals = 0` (configurable) | 1 token = 1 participación entera, como en un registro de socios |
| `setRentDistributor` solo una vez | Si se cambiara, el distribuidor antiguo dejaría de recibir los hooks y calcularía mal lo que se debe |
| `compliance` inmutable y `bindToken` solo con supply 0 | El contador de titulares debe empezar en 0 y seguir todos los movimientos |
| Errores personalizados (`error X()`) en lugar de `require("texto")` | Más baratos en gas y con parámetros útiles para depurar |
| Funciones de agente que se saltan el compliance | Son la vía legal para casos excepcionales; están separadas y emiten eventos propios |
| Contabilizar lo **recibido** en `depositRent` | Robustez frente a tokens con comisión por transferencia |
| Token, registro y compliance actualizables (UUPS) y distribuidor inmutable | Poder corregir la lógica sin migrar balances, pero sin que nadie pueda tocar el USDC custodiado |
| `maxSupply` seguro por defecto (0 hasta fijarlo) | Un agente comprometido no puede diluir a los inversores |
| Guardián que solo puede *quitar* poder | Reacción inmediata ante incidentes sin abrir una puerta trasera |

## Relación con ERC-3643 (T-REX)

[ERC-3643](https://eips.ethereum.org/EIPS/eip-3643) es el estándar de referencia para security tokens permisionados. Este sistema sigue su arquitectura (token + registro de identidades + compliance + agente) y los nombres de sus funciones (`forcedTransfer`, `recoveryAddress`, `freezePartialTokens`, `setAddressFrozen`, hooks `created`/`transferred`/`destroyed`), con estas simplificaciones:

| ERC-3643 completo | Este sistema |
|---|---|
| Identidad con **ONCHAINID** (ERC-734/735) y *claims* firmados por emisores de confianza | País y caducidad de KYC guardados por el agente |
| Un inversor puede tener varias wallets ligadas a su identidad | Una wallet = un inversor |
| Compliance **modular** (se añaden y quitan módulos) | Un contrato con reglas fijas configurables |
| Despliegue con proxies y factoría (upgradeable) | Proxies UUPS con timelock y multisig (sin factoría) |
| Distribución de rentas | No forma parte del estándar: añadida aquí |

Si se necesita interoperar con el ecosistema ERC-3643 (plataformas y exchanges que lo soportan), lo recomendable es usar la [implementación oficial auditada](https://github.com/ERC-3643/ERC-3643) y conectar este `RentDistributor`.

## Limitaciones y mejoras posibles

- **Captura oportunista de renta** (hallazgo RWA-04 de la [auditoría](AUDITORIA.md)): repartir cada depósito linealmente durante el periodo, en lugar de todo de golpe.
- **Monitorización** de eventos de gobierno y de agente con alertas.
- **Gobernanza**: votaciones de los titulares (p. ej. sobre la venta del inmueble) con `ERC20Votes`.
- **Liquidación por venta del inmueble**: depositar el precio de venta y quemar todos los tokens.
