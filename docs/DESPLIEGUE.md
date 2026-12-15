# Despliegue y operación

## 1. Gestión de claves: keystore cifrado de Foundry

**Nunca** pongas una clave privada en `.env` ni la pases con `--private-key` en redes reales: queda en el historial de la terminal y en archivos que se pueden filtrar. Usa el keystore cifrado:

```bash
cast wallet import deployer --interactive   # pide la clave privada y una contraseña; la guarda cifrada en ~/.foundry/keystores/
cast wallet list                            # cuentas importadas
cast wallet address --account deployer      # dirección
```

En cada comando se usa `--account deployer` y Foundry pide la contraseña. La wallet `deployer` es **desechable**: tras el despliegue no conserva ningún rol. En mainnet, firma con hardware wallet (`--ledger` o `--trezor`).

## 2. Preparación

```bash
git submodule update --init --recursive   # forge-std y OpenZeppelin
npm ci                                    # @openzeppelin/upgrades-core (versión fijada)
cp .env.example .env                      # y rellena los valores
set -a && source .env && set +a           # carga las variables en la terminal
```

Los scripts validan las implementaciones con el plugin de OpenZeppelin, que necesita el perfil `upgrades` (`ffi`) y un build completo y limpio. `forge script` solo compila el script y sus dependencias, así que **compila antes el proyecto entero**:

```bash
forge clean && FOUNDRY_PROFILE=upgrades forge build
```

## 3. Qué despliega el script

```
TimelockController ── la Safe propone/ejecuta/cancela; sin admin externo
IdentityRegistry    ── proxy ERC-1967 + implementación UUPS
PropertyCompliance  ── proxy ERC-1967 + implementación UUPS
PropertyToken       ── proxy ERC-1967 + implementación UUPS (maxSupply = MAX_SUPPLY)
RentDistributor     ── contrato normal (no actualizable), conectado al token
Roles: admin + upgrader → timelock · guardián → Safe · agente · depositante · el deployer renuncia a todo
```

Fuera de la red local, el script **se niega a desplegar** si:
- `MULTISIG_ADDRESS` es una EOA en lugar de un contrato (Safe),
- `TIMELOCK_DELAY` es menor de 1 día,
- falta `MAX_SUPPLY`, `USDC_ADDRESS` o algún rol,
- la multisig o el agente son la propia wallet que despliega.

## 4. Red local (anvil)

```bash
anvil                                                                     # terminal 1
forge clean && FOUNDRY_PROFILE=upgrades forge build                       # terminal 2
FOUNDRY_PROFILE=upgrades forge script script/DeployProperty.s.sol --rpc-url localhost --broadcast \
  --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
```

En local, si `USDC_ADDRESS` está vacío se despliega un USDC simulado, y los roles vacíos toman la dirección del deployer. Las cuentas de anvil son públicas: solo sirven en local.

### Operativa con `cast`

```bash
RPC=http://127.0.0.1:8545
OPS=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266     # agente / depositante en local
ANA=0x70997970C51812dc3A010C7d01b50e0d17dc79C8     # inversora
USDC=...; REG=...; TOKEN=...; DIST=...             # direcciones impresas por el script (proxies)
EXP=$(( $(date +%s) + 365*24*3600 ))

cast send $REG "registerIdentity(address,uint16,uint64)" $ANA 724 $EXP --rpc-url $RPC --unlocked --from $OPS   # KYC (724 = España)
cast send $TOKEN "mint(address,uint256)" $ANA 600 --rpc-url $RPC --unlocked --from $OPS                        # emisión
cast send $USDC "mint(address,uint256)" $OPS 1000000000 --rpc-url $RPC --unlocked --from $OPS                  # USDC simulado
cast send $USDC "approve(address,uint256)" $DIST 1000000000 --rpc-url $RPC --unlocked --from $OPS
cast send $DIST "depositRent(uint256)" 1000000000 --rpc-url $RPC --unlocked --from $OPS                        # 1.000 USDC de renta
cast call $DIST "claimable(address)(uint256)" $ANA --rpc-url $RPC
cast send $DIST "claim()" --rpc-url $RPC --unlocked --from $ANA
```

Para entender un error, `cast decode-error <datos>`; para identificar un selector, `cast 4byte <selector>`.

## 5. Testnet Amoy

1. Crea una **Safe en Amoy** en https://app.safe.global (será `MULTISIG_ADDRESS`).
2. Consigue POL de test (https://faucet.polygon.technology o el faucet de Alchemy) para la wallet `deployer`, y USDC de test en https://faucet.circle.com.
3. En `.env`: `USDC_ADDRESS=0x41E94Eb019C0762f9Bfcf9Fb1E58725BfB0e7582`, `MULTISIG_ADDRESS`, `AGENT_ADDRESS`, `RENT_DEPOSITOR_ADDRESS` y `MAX_SUPPLY`.
4. Simulación (no envía nada):
   ```bash
   forge clean && FOUNDRY_PROFILE=upgrades forge build
   FOUNDRY_PROFILE=upgrades forge script script/DeployProperty.s.sol --rpc-url amoy --account deployer
   ```
5. Despliegue real con verificación en Polygonscan:
   ```bash
   FOUNDRY_PROFILE=upgrades forge script script/DeployProperty.s.sol --rpc-url amoy --account deployer --broadcast --verify
   ```
6. Las direcciones quedan en `broadcast/DeployProperty.s.sol/80002/run-latest.json`. Este archivo **sí** se versiona: es el registro de lo desplegado.

En Polygonscan, marca cada proxy como proxy (*More → Is this a proxy?*) para que el explorador muestre las funciones de la implementación.

## 6. Comprobaciones después del despliegue

```bash
ADMIN=0x0000000000000000000000000000000000000000000000000000000000000000
UPGRADER=$(cast keccak UPGRADER_ROLE); GUARDIAN=$(cast keccak GUARDIAN_ROLE)
for C in $REG $COMP $TOKEN; do
  cast call $C "hasRole(bytes32,address)(bool)" $ADMIN $TIMELOCK --rpc-url amoy     # true
  cast call $C "hasRole(bytes32,address)(bool)" $UPGRADER $TIMELOCK --rpc-url amoy  # true
  cast call $C "hasRole(bytes32,address)(bool)" $ADMIN $DEPLOYER --rpc-url amoy     # false
done
cast call $TOKEN "hasRole(bytes32,address)(bool)" $GUARDIAN $SAFE --rpc-url amoy     # true
cast call $TIMELOCK "getMinDelay()(uint256)" --rpc-url amoy
cast call $TOKEN "maxSupply()(uint256)" --rpc-url amoy
cast call $TOKEN "version()(string)" --rpc-url amoy
cast storage $TOKEN 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc --rpc-url amoy   # implementación (slot ERC-1967)
```

## 7. Actualizar un contrato (upgrade)

### 7.1 Escribir la nueva versión

- Hereda de la versión actual o cópiala, y anota `/// @custom:oz-upgrades-from src/PropertyToken.sol:PropertyToken`.
- **No** cambies el orden ni el tipo de los campos del struct ERC-7201 existente. Añade campos al final o crea un struct nuevo con otro espacio de nombres.
- Nada de `constructor` con estado, `immutable` ni inicializadores en línea.
- Si necesitas inicializar estado nuevo: `function initializeV2(...) external reinitializer(2) onlyRole(DEFAULT_ADMIN_ROLE)`.
- Sube `version()`.
- Pasa **toda** la suite: unitarios, invariantes (que ya ejecutan upgrades) y `FOUNDRY_PROFILE=upgrades forge test`.

### 7.2 Proponer, esperar y ejecutar

```bash
forge clean && FOUNDRY_PROFILE=upgrades forge build
PROXY_ADDRESS=$TOKEN TIMELOCK_ADDRESS=$TIMELOCK NEW_IMPLEMENTATION=PropertyTokenV2.sol \
UPGRADE_CALLDATA=$(cast calldata "initializeV2(string,bytes32)" "ipfs://..." 0x...) \
FOUNDRY_PROFILE=upgrades forge script script/ProposeUpgrade.s.sol --rpc-url amoy --account deployer --broadcast --verify
```

El script valida la nueva implementación contra la actual, la despliega (sin tocar el proxy) e imprime dos transacciones:

1. **Ahora**: en la Safe, *New transaction → Transaction Builder*. Destino `TIMELOCK`, valor 0 y los datos de la *Transacción 1* (`schedule`). Los firmantes la aprueban.
2. **Durante el retraso**: cualquiera puede revisar la operación on-chain (evento `CallScheduled`). Si algo no cuadra, la Safe la cancela con `cancel(operationId)`.
3. **Tras el retraso**: en la Safe, la *Transacción 2* (`execute`).

```bash
cast call $TOKEN "version()(string)" --rpc-url amoy    # comprueba la nueva versión
```

Este procedimiento se ha ensayado de punta a punta en una cadena local (anvil): la ejecución antes del retraso se rechaza con `TimelockUnexpectedOperationState` y, después del retraso, el proxy queda en la V2 con su estado nuevo inicializado en la misma transacción.

## 8. Emergencias (guardián, sin timelock)

Desde la Safe, en el *Transaction Builder*:

| Situación | Transacción |
|---|---|
| Comportamiento anómalo en transferencias | `PropertyToken.pause()` |
| Problema en el reparto o en los cobros | `RentDistributor.pause()` (las transferencias del token siguen funcionando) |
| Clave del agente comprometida | `PropertyToken.emergencyRevokeAgent(agente)` y `IdentityRegistry.emergencyRevokeAgent(agente)` |
| Volver a la normalidad | `unpause()`; el nuevo agente se concede **por el timelock** (`grantRole`) |

El guardián nunca puede conceder roles, actualizar contratos ni mover fondos.

## 9. Polygon PoS (mainnet)

Antes, revisa la checklist de [SEGURIDAD.md](SEGURIDAD.md#6-checklist-antes-de-desplegar-en-mainnet) y las recomendaciones de [AUDITORIA.md](AUDITORIA.md#9-recomendaciones-antes-de-mainnet).

```bash
# .env: USDC_ADDRESS=0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359 (USDC nativo de Circle en Polygon PoS)
#       MULTISIG_ADDRESS=<Safe>  AGENT_ADDRESS=<Safe operativa>  RENT_DEPOSITOR_ADDRESS=<wallet SPV>
#       MAX_SUPPLY=<participaciones>  TIMELOCK_DELAY=172800 (o más)
forge clean && FOUNDRY_PROFILE=upgrades forge build
FOUNDRY_PROFILE=upgrades forge script script/DeployProperty.s.sol --rpc-url polygon --account deployer           # simulación
FOUNDRY_PROFILE=upgrades forge script script/DeployProperty.s.sol --rpc-url polygon --account deployer --broadcast --verify
```

## 10. Costes de gas de referencia

Operaciones medidas con `forge test --gas-report` (mediana, a través del proxy, sin los 21.000 de gas base de cada transacción). Despliegue medido con los recibos reales de un despliegue en anvil.

| Operación | Gas |
|---|---|
| `registerIdentity` | ~28.000 |
| `mint` | ~89.000 |
| `transfer` entre inversores | ~96.000 |
| `depositRent` | ~82.000 – 150.000 |
| `claim` | ~119.000 |
| `schedule` / `execute` del timelock | ~57.000 / ~52.000 + la llamada |
| Despliegue completo (timelock, 3 implementaciones + 3 proxies, distribuidor, configuración; 28 transacciones) | ~10.400.000 |

En Polygon, con el precio de gas habitual, cada operación cuesta una fracción de céntimo y el despliegue completo, unos pocos POL.
