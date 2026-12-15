# Seguridad

> ⚠️ **Estado**: los contratos han pasado una **revisión interna** ([AUDITORIA.md](AUDITORIA.md)), pero **no una auditoría externa**. No deben gestionar fondos reales sin ella.

Este documento resume las prácticas y el proceso. El detalle de los hallazgos, la checklist OWASP SCSVS y los resultados de las herramientas están en [AUDITORIA.md](AUDITORIA.md).

## 1. Modelo de amenazas

| Actor | Qué podría intentar | Mitigación |
|---|---|---|
| Inversor malicioso | Cobrar renta de más, transferir a wallets sin KYC, eludir el lock-up | Acumulador con redondeo a la baja, invariantes de solvencia, `_checkTransfer` en `transfer` y `transferFrom` |
| Atacante externo | Reentrancy en `claim`, llamar a los hooks, inicializar una implementación, adelantarse a `initialize` | `nonReentrant`, CEI, `onlyToken`, `_disableInitializers()`, proxies inicializados en su constructor |
| Agente comprometido | Mover tokens ajenos, emitir para diluir | Agente = multisig, **`maxSupply`**, revocación inmediata por el guardián, eventos |
| Multisig comprometida | Upgrade malicioso, concederse roles | **Timelock**: cada operación es visible durante el retraso y se puede cancelar |
| Clave del deployer filtrada | Control de los contratos | El deployer renuncia a todos sus roles al terminar (verificado por tests) |
| Depositante | Depositar tokens que no son USDC | `paymentToken` inmutable; se contabiliza lo realmente recibido |
| Emisor de USDC (Circle) | Lista negra de un inversor o del distribuidor | *Pull payment*: solo afecta al bloqueado (test de fork); riesgo residual R-3 |

## 2. Buenas prácticas aplicadas

| Práctica | Dónde |
|---|---|
| Compilador fijo (`0.8.39`) y librerías auditadas (OpenZeppelin v5.7.0) | Todos |
| Control de acceso por roles con mínimo privilegio y separación admin/upgrader/agente/guardián | Todos |
| **Gobierno con retraso**: Safe → TimelockController → admin y upgrades | `script/lib/PropertyDeployment.sol` |
| **Guardián que solo puede quitar poder** (pausar, revocar agentes) | `emergencyRevokeAgent`, `pause` |
| UUPS con `_disableInitializers()`, almacenamiento ERC-7201 y sin `immutable` | `src/utils/UpgradeableAccessControl.sol` |
| Validación de upgrades con `@openzeppelin/upgrades-core` antes de desplegar | `script/DeployProperty.s.sol`, `script/ProposeUpgrade.s.sol` |
| Versiones nuevas con `reinitializer` atómico y restringido al admin | `test/mocks/PropertyTokenV2.sol` (patrón) |
| Checks-Effects-Interactions, `ReentrancyGuard` (primer modificador) y `SafeERC20` | `RentDistributor` |
| **Pull payments** y algoritmos O(1) (sin bucles sobre inversores) | `RentDistributor`, `PropertyCompliance` |
| Configuración crítica de un solo uso | `setRentDistributor`, `bindToken` |
| Fondos de los inversores no retirables por nadie; el excedente se reparte | `recoverERC20`, `distributeSurplus` |
| Valores seguros por defecto | `maxSupply = 0` hasta fijarlo; barreras de producción en el script |
| `SafeCast` en conversiones de parámetros | Script de despliegue |
| Eventos en cada cambio relevante; sin datos personales on-chain | Todos |
| GitHub Actions fijadas por hash y `ffi` limitado a un perfil propio | CI, `foundry.toml` |

## 3. Estrategia de pruebas

| Tipo | Qué aporta | Dónde |
|---|---|---|
| **Unitarias** | Cada función, con el **error exacto** de cada `revert` | `test/*.t.sol` |
| **Fuzzing** | Miles de entradas aleatorias, incluidas direcciones arbitrarias en los controles de acceso | `testFuzz_*` |
| **Invariantes** | Secuencias aleatorias de operaciones (incluidos **upgrades por el timelock**, pausas y donaciones) con propiedades que deben cumplirse siempre | `test/invariant/` |
| **Fork de Polygon mainnet** | Integración con el **USDC real** (lista negra) y una **Safe 2-de-3 real** | `test/fork/` |
| **Validación de upgrades** | Plugin de OpenZeppelin, más un control negativo con una V2 insegura | `test/upgrades/` |
| **Script de despliegue** | Cableado, roles, renuncia del deployer y barreras de producción | `test/upgrades/DeployProperty.t.sol` |

Lecciones aprendidas en este proyecto:
- **Revisa la columna *Reverts* del informe de invariantes.** Si una acción revierte el 100 % de las veces, el fuzzer no la está probando. Pasó con `toggleFrozen`: leer `token.isFrozen()` como argumento consumía el `vm.prank`.
- **Un `vm.expectRevert()` genérico puede ocultar fallos.** Un test "pasaba" porque falló npm, no por lo que se quería probar. Exige siempre el error exacto.
- **`expectRevert` se aplica a la siguiente llamada externa**, aunque sea una lectura dentro de un helper.
- **Ejecuta los procedimientos reales**, no solo los tests: el script de upgrade fallaba en una cadena local por un detalle de compilación que los tests no reproducían.
- **Cobertura ≠ seguridad**: dos hallazgos (RWA-01 y RWA-02) salieron de la revisión manual con un 99 % de cobertura.

## 4. Hallazgos aceptados del linter

| Lint | Dónde | Por qué se acepta |
|---|---|---|
| `block-timestamp` | Caducidad del KYC y lock-up | Plazos de días o meses: unos segundos de desviación no tienen impacto |
| `incorrect-strict-equality` | Contador de titulares | Igualdad exacta intencionada, evaluada después de mover balances y verificada por invariante |
| `calls-loop`, `require-revert-in-loop` | `batchMint`, `batchRegisterIdentity` | Operaciones "todo o nada" a propósito; llaman a contratos propios |
| `mixed-case-function` | `__UpgradeableAccessControl_init` | Convención de OpenZeppelin para inicializadores |

Se silencian línea a línea (`forge-lint: disable-next-line`) o en `foundry.toml`, siempre con la justificación. **Nunca se silencia un aviso sin explicar por qué.**

## 5. Herramientas

| Herramienta | Tipo | Comando |
|---|---|---|
| `forge lint` | Linter con reglas de seguridad | `forge lint` |
| [Slither](https://github.com/crytic/slither) | Análisis estático (Trail of Bits) | `slither . --config-file slither.config.json` |
| `slither-check-upgradeability` | Seguridad de proxies | `slither-check-upgradeability . PropertyToken` |
| `slither-check-erc` | Conformidad con el estándar | `slither-check-erc . PropertyToken --erc ERC20` |
| [OpenZeppelin upgrades-core](https://docs.openzeppelin.com/upgrades-plugins/) | Validación de upgrades y storage layout | `forge clean && FOUNDRY_PROFILE=upgrades forge test` |
| [Aderyn](https://github.com/Cyfrin/aderyn) | Análisis estático (Cyfrin) | `aderyn .` |
| [Halmos](https://github.com/a16z/halmos) | Verificación formal reutilizando tests de Foundry | `halmos` |
| [Echidna](https://github.com/crytic/echidna) / [Medusa](https://github.com/crytic/medusa) | Fuzzers de propiedades | Ver su documentación |
| `forge coverage` | Cobertura | `forge coverage --no-match-coverage '(test\|script)/'` |

## 6. Checklist antes de desplegar en mainnet

- [ ] Todos los tests pasan: `FOUNDRY_PROFILE=ci forge test` (con `POLYGON_RPC_URL`) y `FOUNDRY_PROFILE=upgrades forge test`.
- [ ] Slither sin hallazgos nuevos sin justificar.
- [ ] Revisada la [lista de bugs conocidos de solc](https://docs.soliditylang.org/en/latest/bugs.html) para 0.8.39.
- [ ] **Auditoría externa** completada y hallazgos corregidos.
- [ ] **Revisión por un segundo desarrollador** y protección de la rama `main`.
- [ ] Ensayo completo en Amoy: despliegue, upgrade por el timelock y procedimiento de emergencia.
- [ ] Safe de producción (≥ 3 de 5, hardware wallets); agente = otra Safe.
- [ ] `TIMELOCK_DELAY` ≥ 2 días y `MAX_SUPPLY` = participaciones reales de la SPV.
- [ ] Tras desplegar, comprobado on-chain que el deployer no tiene ningún rol y que admin y upgrader son el timelock.
- [ ] Contratos (implementaciones y proxies) verificados en Polygonscan.
- [ ] Monitorización y alertas de eventos de gobierno y de agente.
- [ ] Plan de respuesta a incidentes y de migración del distribuidor.
- [ ] Revisión legal: folleto o exención, KYC/AML, fiscalidad del reparto de rentas.

## 7. Fuentes para aprender y auditar

**Marcos de verificación (los usados en la auditoría)**
- [OWASP SCSVS](https://github.com/OWASP/owasp-scsvs): Smart Contract Security Verification Standard, la checklist de controles.
- [OWASP SCSTG](https://github.com/OWASP/owasp-scstg): Smart Contract Security Testing Guide, cómo probar cada control.
- [OWASP Smart Contract Top 10](https://owasp.org/www-project-smart-contract-top-10/): las vulnerabilidades más frecuentes.

**Guías de proceso**
- [Trail of Bits: Building Secure Contracts](https://secure-contracts.com): *secure development workflow*, checklist de integración de tokens, guías de Slither y Echidna.
- [OpenZeppelin Upgrades](https://docs.openzeppelin.com/upgrades-plugins/): cómo escribir contratos actualizables y qué valida el plugin.
- [OpenZeppelin Contracts 5.x](https://docs.openzeppelin.com/contracts/5.x/): documentación de las librerías usadas.

**Fundamentos**
- [Solidity: Security Considerations](https://docs.soliditylang.org/en/latest/security-considerations.html).
- [Consensys: Smart Contract Best Practices](https://consensys.github.io/smart-contract-best-practices/).
- [ERC-3643](https://eips.ethereum.org/EIPS/eip-3643) y su [documentación](https://docs.erc3643.org).

**Hallazgos reales (la mejor forma de aprender a auditar)**
- [Solodit](https://solodit.cyfrin.io): buscador de hallazgos de auditorías públicas.
- [Code4rena: informes](https://code4rena.com/reports).
- [DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs): reproducciones en Foundry de hackeos reales.
- [rekt.news](https://rekt.news): análisis de incidentes.

**Formación**
- [Cyfrin Updraft](https://updraft.cyfrin.io): cursos gratuitos de Solidity, Foundry y auditoría.
- [Foundry Book](https://getfoundry.sh): fuzzing, invariantes, fork testing y cheatcodes.
