# Informe de auditoría interna de seguridad

| | |
|---|---|
| **Sistema** | Tokenización inmobiliaria con reparto de rentas (Polygon PoS) |
| **Tipo** | Revisión interna previa a una auditoría externa. **No es independiente** y no sustituye a una auditoría de terceros |
| **Fecha** | 2026-12-15 |
| **Marco de control** | OWASP Smart Contract Security Verification Standard (SCSVS v0.1) |
| **Guía de pruebas** | OWASP Smart Contract Security Testing Guide (SCSTG) |
| **Guías de proceso** | Trail of Bits, *Secure Development Workflow*; OpenZeppelin, *Upgrades* y *Audit Readiness* |
| **Nivel objetivo** | SCSVS L2 (contratos que manejan activos financieros), con controles L3 en gobierno y upgrades |

## 1. Resumen ejecutivo

El sistema tokeniza la participación en un inmueble (token permisionado inspirado en ERC-3643) y reparte el alquiler en USDC con un patrón *pull payment*. Tres de los contratos son actualizables (UUPS) y su gobierno pasa por una Safe multisig y un `TimelockController`.

| Severidad | Encontrados | Corregidos | Reconocidos |
|---|---|---|---|
| Crítica | 0 | — | — |
| Alta | 0 | — | — |
| Media | 1 | 1 | 0 |
| Baja | 3 | 2 | 1 |
| Informativa | 6 | 4 | 2 |

**Conclusión**: no se han identificado vulnerabilidades críticas ni altas. Se corrigió el hallazgo de severidad media (emisión ilimitada por un agente comprometido). El riesgo principal es de **centralización**: el agente y la multisig tienen poderes amplios, que exige la regulación de valores. Están acotados con timelock, guardián, límite de emisión y separación de roles. Antes de mainnet son **obligatorias** una auditoría externa y la revisión por un segundo desarrollador (ver §9).

## 2. Alcance

| Archivo | SLOC | SHA-256 (16 primeros) |
|---|---|---|
| `src/IdentityRegistry.sol` | 90 | `43687a9413905706` |
| `src/PropertyCompliance.sol` | 136 | `f3d789746d6e733c` |
| `src/PropertyToken.sol` | 252 | `2c586d62854c9e70` |
| `src/RentDistributor.sol` | 126 | `c77d14916b2c2f34` |
| `src/utils/UpgradeableAccessControl.sol` | 18 | `7d55f3b719373d1e` |
| `src/interfaces/*.sol` (4 archivos) | 34 | — |
| `script/lib/PropertyDeployment.sol` | 103 | `d7b628962478f954` |
| `script/DeployProperty.s.sol` | 80 | `fbe9404da2fcd9d8` |
| `script/ProposeUpgrade.s.sol` | 46 | `386f474a482fabec` |

**Fuera de alcance** (se confía en sus propias auditorías): OpenZeppelin Contracts y Contracts Upgradeable v5.7.0, `TimelockController`, Safe v1.4.1, el contrato USDC de Circle, y los mocks de `test/`.

**Entorno**: Solidity 0.8.39 (optimizador, 200 runs, EVM Cancun), Foundry 1.10.1, `@openzeppelin/upgrades-core` 1.48.0 y Slither 0.11.4.

## 3. Metodología

### 3.1 OWASP SCSVS como columna vertebral

Se recorrieron las 11 categorías (S1–S11) de SCSVS. Para cada control aplicable se registró su estado y la evidencia (código o test) en el §7. Los controles de componentes que no existen en el sistema (oráculos, puentes, Merkle, stETH, NFTs, ZK, Uniswap) se marcan como no aplicables (N/A).

### 3.2 OWASP SCSTG para las pruebas

Cada capítulo de SCSTG se tradujo en tests ejecutables (§8): pruebas positivas, negativas (`test_RevertWhen_*`), fuzzing e invariantes.

### 3.3 Trail of Bits: *Secure Development Workflow*

| Paso | Qué se hizo |
|---|---|
| 1. Problemas conocidos | Slither (100 detectores) y `forge lint`, con triaje de cada resultado (§6.1) |
| 2. Características especiales | `slither-check-upgradeability` (proxies), `slither-check-erc` (ERC-20) y checklist de integración de tokens para USDC (lista negra, decimales, comisiones) |
| 3. Inspección visual | Printers `human-summary` e inventario de funciones, modificadores y roles (§4) |
| 4. Propiedades de seguridad | Documentadas como invariantes ejecutables (fuzzing con estado, §6.4) |
| 5. Revisión manual | Línea a línea, guiada por la checklist SCSVS. Encontró RWA-01 y RWA-02, que ninguna herramienta detectó |

### 3.4 OpenZeppelin: seguridad de upgrades y preparación para auditoría

- Validación automática con `@openzeppelin/upgrades-core` de cada implementación y de cada upgrade (constructores, `immutable`, inicializadores en línea, `delegatecall`/`selfdestruct` y compatibilidad del *storage layout*).
- Almacenamiento con espacios de nombres ERC-7201, `_disableInitializers()` en los constructores, proxies inicializados en el mismo constructor y `reinitializer` para las versiones nuevas.
- *Audit readiness*: documentación de arquitectura, NatSpec en todas las funciones, tests reproducibles, alcance con hashes y supuestos de confianza explícitos.

## 4. Modelo del sistema y de confianza

| Actor | Poderes | Retraso | Supuesto de confianza |
|---|---|---|---|
| **Safe multisig** (vía timelock) | Upgrades, conceder/retirar roles, cambiar reglas de compliance, cambiar el registro, `setMaxSupply` | ≥ 1 día (2 por defecto) | Mayoría honesta de firmantes; claves en hardware wallets |
| **Safe multisig** (guardián, directo) | Pausar/despausar token y distribuidor; retirar `AGENT_ROLE` | Ninguno | Ídem. Solo puede *quitar* poderes, nunca concederlos |
| **Agente** | KYC, emitir (≤ `maxSupply`), quemar, congelar, transferencias forzadas, recuperación de wallets | Ninguno | Operador regulado; idealmente otra multisig |
| **Depositante** | Depositar renta y repartir el excedente | Ninguno | Solo puede *añadir* fondos |
| **Inversor** | Transferir (con reglas), cobrar | — | No confiable |
| **Deployer** | Ninguno tras el despliegue | — | Clave desechable; renuncia a todos sus roles (verificado por tests) |
| **Circle (USDC)** | Puede poner en lista negra a inversores o al distribuidor | — | Dependencia externa (ver R-3) |

## 5. Hallazgos

### RWA-01 · Un agente comprometido podía emitir tokens sin límite — **Media** · Corregido

- **SCSVS**: S4.2.A2, S1.3.C1
- **Descripción**: `mint` y `batchMint` solo exigían `AGENT_ROLE`. Con la clave del agente, un atacante podía emitir millones de tokens a una wallet verificada (por ejemplo, una que controle o que registre como agente) y llevarse la mayor parte de las rentas futuras, diluyendo a todos los inversores. El guardián puede revocar al agente, pero solo *después* del daño.
- **Corrección**: tope de emisión `maxSupply`, que solo el admin (timelock) puede cambiar y nunca por debajo del supply actual. Vale 0 tras `initialize` (seguro por defecto: no se puede emitir hasta configurarlo), y el script exige `MAX_SUPPLY` fuera de la red local.
- **Evidencia**: `test_RevertWhen_MintExceedsMaxSupply`, `test_NewTokenCannotMintUntilMaxSupplyIsSet`, `test_RevertWhen_AgentChangesMaxSupply`, `testFuzz_SupplyNeverExceedsCap` y el invariante `invariant_SupplyNeverExceedsCap`.

### RWA-02 · El USDC enviado directamente al distribuidor quedaba bloqueado — **Baja** · Corregido

- **SCSVS**: S3.3.B2, S9.1.A1 (por analogía con fondos bloqueados)
- **Descripción**: `depositRent` contabiliza solo lo recibido en esa llamada. Una transferencia directa de USDC al contrato no se repartía, y `recoverERC20` no permite retirar el token de pago (a propósito, para proteger a los inversores), así que esos fondos quedaban bloqueados para siempre. Slither lo marcó como `incorrect-equality` por otra razón; se detectó en la revisión manual del falso positivo.
- **Corrección**: `surplusBalance()` expone el excedente y `distributeSurplus()` (depositante) lo reparte como renta.
- **Evidencia**: `test_DirectTransfersCanBeDistributedAsRent`, sus casos de error, y el invariante de contabilidad con donaciones aleatorias (acciones `donate` y `distributeSurplus` del handler).

### RWA-03 · Truncamiento silencioso de parámetros en el script de despliegue — **Baja** · Corregido

- **SCSVS**: S7.1.A1
- **Descripción**: `uint8(vm.envOr("TOKEN_DECIMALS"))` y `uint64(vm.envOr("LOCKUP_ENDS_AT"))` truncaban sin avisar. `TOKEN_DECIMALS=256` se desplegaba como 0 decimales.
- **Corrección**: `SafeCast.toUint8` y `SafeCast.toUint64`, que revierten si el valor no cabe.

### RWA-04 · Captura oportunista de renta antes de un depósito — **Baja** · Reconocido

- **SCSVS**: S3 (lógica económica), S1.3.A1
- **Descripción**: el acumulador reparte cada depósito según los balances *en ese momento*. Un inversor que vea `depositRent` en el mempool puede comprar tokens justo antes y venderlos justo después, quedándose con la renta de un periodo que no financió.
- **Por qué se acepta**: solo pueden participar inversores con KYC, las transferencias pasan por compliance (lock-up configurable) y la contraparte debe aceptar el precio (en un mercado OTC permisionado, el precio incluye la renta devengada).
- **Mitigaciones recomendadas**: depositar con un RPC privado (por ejemplo, Polygon Private Mempool o un *relay*), publicar un calendario de depósitos para que el precio lo descuente o, en una versión futura, repartir cada depósito linealmente durante el periodo (*streaming*, al estilo de `rewardRate`).

### RWA-05 · Parámetro que oculta una función en `ICompliance.bindToken` — **Informativa** · Corregido

- **Herramienta**: Slither `shadowing-local`. El parámetro `token` se renombró a `token_`.

### RWA-06 · Tests que pasaban por la razón equivocada — **Informativa** · Corregido

- **SCSVS**: S2.3.B4
- **Descripción**: tres tests usaban `vm.expectRevert()` genérico o un helper con llamadas intermedias. Uno de ellos (la validación de la V2 insegura) **pasaba porque falló la instalación de npm**, no porque detectara el problema. En los tests de fork, `expectRevert` se consumía en una lectura previa a la transacción de la Safe.
- **Corrección**: cada test exige el error exacto (selector y parámetros, o el texto del motivo), y la firma de la Safe se separa de su ejecución.

### RWA-07 · El script de propuesta de upgrade no encontraba la nueva implementación — **Informativa** · Corregido

- **SCSVS**: S1.2.A3
- **Descripción**: `forge script` compila solo el script y sus dependencias, así que el artefacto de la nueva implementación no existía. Se detectó ejecutando el procedimiento real contra una cadena local, porque los tests (que compilan todo) no lo reproducían.
- **Corrección**: el procedimiento documentado compila el proyecto completo antes (`forge clean && FOUNDRY_PROFILE=upgrades forge build`).

### RWA-08 · `upgradeToAndCall` es `payable` — **Informativa** · Reconocido

- **SCSVS**: S9.1.A1
- **Descripción**: la función es `payable`, heredada de OpenZeppelin. El ETH enviado en un upgrade quedaría en el proxy sin forma de retirarlo. Solo el timelock puede llamarla, y el procedimiento usa `value = 0`.

### RWA-09 · Un *spender* congelado puede mover tokens de terceros con `transferFrom` — **Informativa** · Reconocido

- **Descripción**: la congelación se comprueba en el emisor y en el receptor, no en el *spender*. Un operador congelado puede mover tokens de un inversor que le dio *allowance* hacia otro inversor verificado, pero nunca recibirlos. Es el mismo comportamiento que la implementación de referencia T-REX.

### RWA-10 · Patrón de inicialización de versiones nuevas — **Informativa** · Corregido (proceso)

- **SCSVS**: S1.1.B5, S1.2.C4
- **Descripción**: el validador exige que cada versión defina su inicializador. Se estableció el patrón: `reinitializer(N)` ejecutado en el mismo `upgradeToAndCall` y protegido con `onlyRole(DEFAULT_ADMIN_ROLE)`, de modo que ni siquiera un upgrade sin datos de inicialización deja la función expuesta a terceros.
- **Evidencia**: `test_RevertWhen_ReinitializerCalledAgain`, `test_RevertWhen_AttackerCallsReinitializerAfterUpgradeWithoutInit`.

### Riesgos residuales aceptados

| ID | Riesgo | Mitigación vigente | Recomendación |
|---|---|---|---|
| R-1 | Centralización del agente (transferencias forzadas, congelación, KYC) | Multisig, revocación inmediata por el guardián, `maxSupply`, eventos por acción | Agente = otra Safe; monitorización de `ForcedTransfer`, `RecoverySuccess` y `IdentityRegistered` |
| R-2 | Disponibilidad de la Safe (si pierde el quórum, no hay upgrades ni cambios de roles) | Umbral 2-de-3 o superior | Política de custodia de claves y de rotación de firmantes |
| R-3 | Circle pone en lista negra el distribuidor: nadie puede cobrar | La contabilidad se conserva (test de fork) | Plan de contingencia: pausar, nuevo distribuidor mediante un upgrade del token |
| R-4 | Bug en el distribuidor (no actualizable por diseño) | Pausa del guardián | Migración: pausar, upgrade del token con un `setRentDistributor` de migración y reparto del saldo |
| R-5 | Un upgrade futuro rompe los hooks de `_update` | Invariantes que se ejecutan *a través* de upgrades | Exigir que toda V2 pase la suite de invariantes y la validación de OpenZeppelin |
| R-6 | Datos de KYC off-chain (el registro confía en el agente) | Sin datos personales on-chain | Conciliación periódica del registro con el proveedor de KYC |

## 6. Resultados de las herramientas

### 6.1 Slither 0.11.4 (100 detectores, solo `src/`)

| Impacto | Detector | N.º | Triaje |
|---|---|---|---|
| Alto | — | 0 | — |
| Medio | `incorrect-equality` | 8 | **Falsos positivos**: early-returns (`== 0`) y contador de titulares (igualdad exacta intencionada, verificada por invariante). Ninguno depende de un saldo manipulable por terceros |
| Bajo | `calls-loop` | 6 | Aceptado: `batchMint`/`batchRegisterIdentity` son "todo o nada" y llaman a contratos propios |
| Bajo | `timestamp` | 3 | Aceptado: plazos de días (KYC, lock-up) |
| Bajo | `shadowing-local` | 0 | Corregido (RWA-05) |
| Info | `assembly` | 3 | Esperado: punteros ERC-7201 (`memory-safe`) |
| Info | `naming-convention` | 1 | Convención de OpenZeppelin (`__X_init`) |
| Info | `unindexed-event-address` | 5 | En librerías de OpenZeppelin |

### 6.2 Comprobaciones especializadas de Trail of Bits

- `slither-check-upgradeability`: sin problemas en las tres implementaciones. Solo el aviso informativo de que necesitan inicialización (se hace de forma atómica en el constructor del proxy). La comparación V1→V2 la cubre `upgrades-core`, que entiende ERC-7201 (Slither no).
- `slither-check-erc ERC20` sobre `PropertyToken`: **conformidad completa** (funciones, tipos de retorno, eventos y parámetros indexados).

### 6.3 OpenZeppelin `upgrades-core` 1.48.0

| Validación | Resultado |
|---|---|
| `IdentityRegistry`, `PropertyCompliance` y `PropertyToken` (V1) | ✅ Seguras para upgrade |
| `PropertyToken` V1 → `PropertyTokenV2` | ✅ Layout compatible |
| `PropertyTokenV2Unsafe` (control negativo) | ✅ Rechazada: constructor, `immutable`, inicializador en línea y falta de inicializador |

### 6.4 Tests

| Tipo | N.º | Detalle |
|---|---|---|
| Unitarios y de error | 110 | Todas las funciones públicas, con el error exacto en cada `revert` |
| Fuzz | 7 | 10.000 ejecuciones cada uno en el perfil CI |
| Invariantes | 1 suite, 9 propiedades | 512 secuencias × 128 llamadas = **65.536 llamadas, 0 reverts**, incluidos upgrades V1↔V2 por el timelock, pausas y donaciones |
| Fork Polygon mainnet | 7 | USDC nativo real (lista negra incluida) y Safe 2-de-3 real v1.4.1 |
| Validación de upgrades y script | 10 | Perfil `upgrades` con el plugin de OpenZeppelin |
| **Total** | **135** | **Todos en verde** |

**Cobertura** (`src/`): 99,7 % de líneas, 99,5 % de sentencias, 95,7 % de ramas y 100 % de funciones. Las ramas sin cubrir son defensivas e inalcanzables con USDC (`received == 0`).

**Invariantes verificados**: contabilidad exacta del USDC · solvencia · polvo de redondeo ≤ 1 unidad por inversor · Σ balances = supply · contador de titulares exacto · congelado ≤ balance · supply ≤ `maxSupply` · el proxy solo apunta a implementaciones aprobadas · solo el timelock tiene admin y upgrade.

## 7. Checklist OWASP SCSVS

✅ cumple · ⚠️ parcial o pendiente · ❌ no cumple · N/A no aplica

### S1 Arquitectura, diseño y modelado de amenazas

| Control | Estado | Evidencia |
|---|---|---|
| S1.1.A1/B1/B2 Modularidad y responsabilidad única | ✅ | Cuatro contratos con una responsabilidad cada uno ([ARQUITECTURA.md](ARQUITECTURA.md)) |
| S1.1.A2/S1.2.A1/A2 Upgrades seguros y controlados | ✅ | UUPS + `UPGRADER_ROLE` exclusivo del timelock; `testFuzz_OnlyTimelockCanUpgrade` |
| S1.1.A4/B6 Storage layout entre versiones | ✅ | ERC-7201 + `upgrades-core`; `test_ProxyStorageIsNamespaced`, `test_V2IsStorageCompatibleWithV1` |
| S1.1.A5 Transferencia de privilegios en dos pasos | ✅ | Alternativa más fuerte: todo cambio de roles es *schedule → retraso → execute* y se puede cancelar durante el retraso |
| S1.1.B5 `onlyInitializing` en inicializadores padre | ✅ | `__UpgradeableAccessControl_init` es `onlyInitializing` |
| S1.1.B7/S1.2.A4 `immutable` entre implementaciones | ✅ | Ningún `immutable` en contratos actualizables; validado por `upgrades-core` |
| S1.1.B10 Sin constructores con estado en proxies | ✅ | Solo `_disableInitializers()` |
| S1.2.A5 `selfdestruct`/`delegatecall` | ✅ | No se usan (solo el `delegatecall` estándar de ERC1967Utils) |
| S1.2.A6/C4 Implementación sin inicializar | ✅ | `test_ImplementationsCannotBeInitialized`, `test_ProxiesCannotBeReinitialized` |
| S1.2.B1–B3 Versiones obsoletas y migración | ✅ | `version()` on-chain; las implementaciones antiguas no tienen estado y no se pueden inicializar |
| S1.2.C1–C3 Elección de proxy documentada | ✅ | UUPS (sin colisión de selectores, a diferencia de Transparent): ARQUITECTURA.md |
| S1.2.C5 Colisión de selectores en Transparent | N/A | No se usa TransparentUpgradeableProxy |
| S1.3.A1/A3/B1–B3 Amenazas identificadas y priorizadas | ✅ | §4, §5 y [SEGURIDAD.md](SEGURIDAD.md) |
| S1.3.A2 Participación de expertos en seguridad | ⚠️ | Pendiente: auditoría externa |
| S1.3.A4 Front-running en propuestas de Governor | N/A | No hay Governor (solo Safe + timelock) |
| S1.3.C1–C3 Mitigaciones probadas | ✅ | Cada hallazgo tiene sus tests (§5) |

### S2 Políticas, procedimientos y gestión del código

| Control | Estado | Evidencia |
|---|---|---|
| S2.1.A1 Compilador actualizado | ✅ | 0.8.39, la última de la rama 0.8 (0.9.0 es incompatible con OpenZeppelin v5) |
| S2.1.A2 Sin funciones obsoletas | ✅ | Sin `selfdestruct`, `tx.origin` ni `send`/`transfer` de ETH |
| S2.1.B1 Revisión por dos desarrolladores independientes | ❌ | **Pendiente**: obligatorio antes de mainnet |
| S2.1.B2–B5 Análisis estático y checklist en la revisión | ✅ | Slither + `forge lint` en CI; esta checklist |
| S2.2.A1–A4 Documentación y convenciones | ✅ | NatSpec completa; `docs/` |
| S2.2.B1–B5 Linter y formateador | ✅ | `forge lint` sin avisos pendientes; `forge fmt --check` en CI |
| S2.3.A1–A5 Unitarios, integración, CI y cobertura | ✅ | §6.4; CI en `.github/workflows/test.yml` |
| S2.3.B1–B4 Tests de seguridad, fuzzing y entradas inválidas | ✅ | `test_RevertWhen_*`, `testFuzz_*` e invariantes |

### S3 Lógica de negocio y seguridad económica

| Control | Estado | Evidencia |
|---|---|---|
| S3.1.A1 Retiros *pull* | ✅ | `RentDistributor.claim` |
| S3.2.A3 Reclamación correcta de recompensas | ✅ | `testFuzz_SplitIsProportional` e invariantes de solvencia y polvo |
| S3.2.A4 Tokens con comisión o comportamiento atípico | ✅ | Se contabiliza lo recibido; `test_TokensWithTransferFeeAreAccountedByAmountReceived` |
| S3.3.A2 Emisor = receptor | ✅ | `test_SelfTransferDoesNotChangeHolderCount` |
| S3.3.A3 `nonReentrant` primero | ✅ | `depositRent`, `distributeSurplus`, `claim` |
| S3.3.A4 Checks-effects-interactions | ✅ | `claim`; eventos antes de las llamadas externas en `recoveryAddress` y `forcedTransfer` |
| S3.3.B1 Funciones únicas no repetibles | ✅ | `bindToken`, `setRentDistributor` e inicializadores de un solo uso |
| S3.3.B2 Simetría depósito/retiro | ✅ | Invariante `UsdcBalanceMatchesAccounting`; RWA-02 |
| Captura oportunista de renta | ⚠️ | RWA-04 (reconocido) |
| S3.1.A2–A4, S3.2.A1/A2/A5 | N/A | Sin cbETH/rETH, Merkle ni tokens con *rebase* |

### S4 Control de acceso y autenticación

| Control | Estado | Evidencia |
|---|---|---|
| S4.1.A1 Visibilidad mínima | ✅ | Helpers `private`; hooks protegidos con `onlyToken` |
| S4.1.B1 Direcciones inesperadas del propio protocolo | ✅ | `setRentDistributor` verifica `distributor.token() == this`; `bindToken` con supply 0 |
| S4.1.C1/S4.2.A1 `msg.sender`, no `tx.origin` | ✅ | No se usa `tx.origin` |
| S4.1.C2 Direcciones bloqueadas por el token (USDC) | ✅ | Test de fork: la lista negra afecta solo al inversor bloqueado |
| S4.1.C4/S4.2.A2/B3 Controles de acceso | ✅ | Matriz de roles (§4); fuzz de acceso en upgrades y timelock |
| S4.2.B2 Lista blanca | ✅ | `IdentityRegistry` |
| S4.3.A1–A5 Gestión de DID | ⚠️ | Simplificado frente a ONCHAINID (ver ARQUITECTURA.md); sin datos personales on-chain |
| S4.3.B1–B5 Credenciales verificables | N/A | Sin *claims* firmados (diferencia documentada con ERC-3643) |

### S5 Interacciones y comunicaciones

| Control | Estado | Evidencia |
|---|---|---|
| S5.1.A3/B1 Superficie de confianza mínima | ✅ | Interfaces mínimas; solo se llama a contratos propios y a USDC |
| S5.1.B4 Fallos externos sin efecto cascada | ✅ | *Pull payment*: un inversor bloqueado no bloquea a los demás (fork) |
| S5.1.B5 Monitorización de interacciones | ⚠️ | Eventos completos; la monitorización (por ejemplo, OpenZeppelin Monitor o Tenderly) está pendiente de desplegar |
| S5.2, S5.3, S5.4 Oráculos, VRF, cross-chain, swaps | N/A | No se usan |

### S6 Prácticas criptográficas

| Control | Estado | Evidencia |
|---|---|---|
| S6.1.B1–B3 Multisig con umbral y gestión de firmantes | ✅ | Safe v1.4.1 real en fork: con 1 firma falla (GS020) y con 2 de 3 se ejecuta |
| S6.1.A1–A5, S6.2 Firmas propias y `ecrecover` | N/A | El sistema no verifica firmas |

### S7 Aritmética y lógica

| Control | Estado | Evidencia |
|---|---|---|
| S7.1.A1 Conversiones explícitas | ✅ | RWA-03 corregido; `SafeCast` |
| S7.1.A2/A5 Overflow y límites | ✅ | Checked arithmetic (0.8); márgenes analizados en el acumulador (`PRECISION = 1e18`) |
| S7.1.A4 División por cero | ✅ | `NoTokenSupply` antes de dividir |
| S7.1.A6/A7 `unchecked` y assembly | ✅ | Sin `unchecked`; assembly solo para punteros de almacenamiento |
| S7.1.A8/S7.2.A6 Precisión y dirección del redondeo | ✅ | Siempre hacia abajo (nunca se paga de más); resto arrastrado; invariante de polvo |
| S7.2.A1 Manipulación por donaciones | ✅ | Los depósitos usan la diferencia de saldo; las donaciones van a `surplusBalance` |
| S7.2.B1 Multiplicar antes de dividir | ✅ | `received * PRECISION / supply` |
| S7.2.A4 Importe mínimo | ✅ | Depósitos de 0 revierten; las transferencias de 0 son ERC-20 estándar y no alteran el estado de compliance |

### S8 Denegación de servicio

| Control | Estado | Evidencia |
|---|---|---|
| S8.1.A3/A4 Bucles y límite de gas | ✅ | Acumulador y contador O(1); los únicos bucles son batch de admin |
| S8.2.A1/A5 Bloqueos | ✅ | Pull payment; los hooks del distribuidor nunca se pausan |
| S8.2.A4 Valores de retorno | ✅ | `SafeERC20` |

### S9 Datos y estado

| Control | Estado | Evidencia |
|---|---|---|
| S9.1.A1 ETH bloqueado | ⚠️ | Ninguna función de negocio es `payable`; RWA-08 (reconocido) |
| S9.1.A2 `delete` de estructuras anidadas | ✅ | `removeIdentity` borra un struct sin mappings anidados |
| S9.2.A1 Datos "privados" on-chain | ✅ | No se guardan datos personales |
| S9.3.A1/A2 Eventos para cambios críticos | ✅ | Todos los cambios de estado relevantes emiten eventos |
| S9.3.B1/B2 Análisis y alertas sobre eventos | ⚠️ | Pendiente de desplegar (ver §9) |

### S10 Gas

| Control | Estado | Evidencia |
|---|---|---|
| S10.1.A1 Optimización | ✅ | Errores personalizados, constantes y storage packing; informe de gas en [DESPLIEGUE.md](DESPLIEGUE.md) |
| S10.2 Capa 2 | ✅ | Polygon PoS |

### S11 Componentes

| Control | Estado | Evidencia |
|---|---|---|
| S11.1.A1 totalSupply coherente en el mint | ✅ | Sin callbacks en el mint; invariante Σ balances = supply |
| S11.1.A3/A5 Transferencias de 0 | ✅ | `test_ZeroAmountOperationsDoNotChangeHolderCount` |
| S11.1.A6 ERC-20 no estándar | ✅ | `SafeERC20`; `slither-check-erc` |
| S11.2–S11.6 | N/A | Sin NFTs, stETH, frxETH ni Uniswap |

## 8. Correspondencia con OWASP SCSTG

| Capítulo SCSTG | Tests |
|---|---|
| Arquitectura y modelado de amenazas | `Governance.t.sol`, `test/upgrades/*` |
| Políticas y gestión del código | CI, `forge lint`, `forge fmt`, Slither |
| Lógica de negocio y seguridad económica | `RentDistributor.t.sol`, invariantes de contabilidad |
| Control de acceso | `test_RevertWhen_*` (AccessControl), `testFuzz_OnlyTimelockCanUpgrade`, `testFuzz_RevertWhen_NonProposerSchedules` |
| Interacciones seguras | `test/fork/PolygonFork.t.sol` (USDC real, Safe real) |
| Prácticas criptográficas | Firmas de la Safe en fork (umbral, orden de firmas) |
| Aritmética y lógica | `testFuzz_SplitIsProportional`, `test_DepositRemainderIsCarriedOver`, `invariant_RoundingDustIsBounded` |
| Denegación de servicio | Lista negra de USDC en fork; pausa del distribuidor sin bloquear transferencias |
| Datos y estado | `test_ProxyStorageIsNamespaced`, `test_UpgradeThroughTimelockPreservesStateAndAccounting` |
| Gas | `forge test --gas-report`, `forge snapshot` |
| Componentes (tokens) | `slither-check-erc`, `PropertyToken.t.sol` |

## 9. Recomendaciones antes de mainnet

1. **Auditoría externa** por una firma independiente, con este informe como punto de partida (S1.3.A2).
2. **Revisión por un segundo desarrollador** con experiencia en seguridad antes de cada merge a `main`, con protección de rama en GitHub (S2.1.B1).
3. **Monitorización** de eventos con alertas para `ForcedTransfer`, `RecoverySuccess`, `AgentRevokedByGuardian`, `RoleGranted`, `CallScheduled` (timelock) y `Upgraded` (S5.1.B5, S9.3.B).
4. **Safe de producción** con umbral de al menos 3 de 5 y firmantes con hardware wallet. El agente debería ser otra Safe distinta.
5. **Ensayo completo en Amoy**: despliegue, un upgrade de punta a punta y el procedimiento de emergencia.
6. **Plan de respuesta a incidentes**: quién pausa, cómo se comunica a los inversores y cómo se migra el distribuidor (R-3, R-4).
7. **Revisión legal** de la oferta, del KYC/AML y de la fiscalidad del reparto.

## 10. Cómo reproducir esta revisión

```bash
git submodule update --init --recursive && npm ci
forge fmt --check && forge lint
FOUNDRY_PROFILE=ci forge test                                   # unitarios, fuzz e invariantes
POLYGON_RPC_URL=<rpc> forge test --match-path "test/fork/*"     # fork de Polygon mainnet
forge clean && FOUNDRY_PROFILE=upgrades forge test               # validación de OpenZeppelin y script
forge coverage --no-match-coverage '(test|script)/'
slither . --config-file slither.config.json
slither-check-upgradeability . PropertyToken
slither-check-erc . PropertyToken --erc ERC20
```
