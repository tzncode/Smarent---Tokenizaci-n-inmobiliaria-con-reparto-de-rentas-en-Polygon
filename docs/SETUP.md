# Entorno de desarrollo

Guía para preparar el equipo y el IDE para trabajar con el proyecto: compilación, pruebas y despliegue en Polygon.

## 1. Software

| Herramienta | Versión | Para qué | Instalación |
|---|---|---|---|
| **Foundry** (forge, cast, anvil, chisel) | 1.10+ | Compilar, probar, desplegar, interactuar con la cadena | `curl -L https://foundry.paradigm.xyz \| bash` y luego `foundryup` |
| **Git** | 2.40+ | Control de versiones y dependencias (submódulos) | Incluido en macOS (Xcode CLT) |
| **Node.js** | 20+ | Validación de upgrades de OpenZeppelin (`npm ci` instala la versión fijada) | https://nodejs.org |
| **Python** | 3.9+ | Slither | `brew install python` o https://www.python.org |
| **Slither** | 0.11+ | Análisis estático de seguridad (Trail of Bits) | `pipx install slither-analyzer` o en un entorno virtual: `python3 -m venv .venv && .venv/bin/pip install slither-analyzer` |
| **Aderyn** (opcional) | última | Análisis estático (Rust, de Cyfrin) | `curl -L https://raw.githubusercontent.com/Cyfrin/up/main/install \| bash` y luego `cyfrinup` |
| **GitHub CLI** (opcional) | última | Crear el repo y PRs desde la terminal | `brew install gh` |
| **Homebrew** (opcional) | última | Gestor de paquetes de macOS | https://brew.sh |

Después de instalar Foundry, comprueba que `~/.foundry/bin` esté en el `PATH` (en `~/.zshrc`):

```bash
export PATH="$PATH:$HOME/.foundry/bin"
forge --version
```

Para actualizar Foundry basta con ejecutar `foundryup`.

## 2. IDE (Antigravity / VS Code)

El repositorio incluye la configuración en `.vscode/`:

- `extensions.json`: el IDE propone instalar las extensiones recomendadas al abrir el proyecto.
- `settings.json`: formateo al guardar con `forge fmt` y exclusión de carpetas generadas.
- `tasks.json`: tareas listas para usar (`Cmd+Shift+P` → *Run Task*): build, test, test del archivo actual, cobertura, gas, anvil y despliegues.

### Extensiones

| Extensión | Para qué |
|---|---|
| **Solidity** (Nomic Foundation) | Resaltado, autocompletado, ir a la definición, errores en vivo, formateo con forge |
| **Even Better TOML** | Edición de `foundry.toml` |
| **DotENV** | Resaltado de `.env` |
| **Error Lens** | Errores del compilador en la misma línea |
| **GitLens** | Historial y blame |
| **Coverage Gutters** | Muestra en el editor qué líneas cubren los tests (lee `lcov.info`) |
| **Solidity Visual Developer** | Resalta patrones de riesgo y genera gráficos de llamadas (útil al auditar) |

> No instales a la vez la extensión de Nomic y la de Juan Blanco (`juanblanco.solidity`): entran en conflicto.

### Ver la cobertura en el editor

1. Ejecuta la tarea **forge: coverage**, que genera `lcov.info`.
2. En la paleta de comandos ejecuta *Coverage Gutters: Display Coverage*.
3. Las líneas cubiertas aparecen en verde y las no cubiertas en rojo.

## 3. Cuentas y claves

| Qué | Para qué | Dónde |
|---|---|---|
| Wallet de desarrollo (MetaMask o Rabby) | Desplegar y operar en testnet. **Nunca** la wallet personal | https://metamask.io, https://rabby.io |
| Proveedor RPC | Conectarse a Polygon y Amoy | Alchemy, Infura o QuickNode |
| API key de Etherscan (V2) | Verificar contratos en Polygonscan (una key sirve para todas las redes) | https://etherscan.io/myapikey |
| POL de testnet (Amoy) | Pagar el gas en la testnet | https://faucet.polygon.technology o el faucet de Alchemy |
| USDC de testnet (Amoy) | Probar el reparto de rentas | https://faucet.circle.com |
| Safe multisig | Admin de los contratos en producción | https://app.safe.global |
| Hardware wallet | Firmar como owner de la Safe | Ledger, Trezor, etc. |

### Redes

| Red | Chain ID | Gas | Explorador |
|---|---|---|---|
| Polygon PoS (mainnet) | 137 | POL | https://polygonscan.com |
| Amoy (testnet) | 80002 | POL de test | https://amoy.polygonscan.com |
| Anvil (local) | 31337 | ETH ficticio | — |

## 4. Primer arranque

```bash
git clone <repo> && cd <repo>
git submodule update --init --recursive   # descarga forge-std y OpenZeppelin en lib/
npm ci                                    # @openzeppelin/upgrades-core (versión exacta de package-lock.json)
cp .env.example .env                      # y rellena los valores
forge build
forge test
```

### Perfiles de Foundry

| Perfil | Para qué | Uso |
|---|---|---|
| `default` | Desarrollo diario: unitarios, fuzz, invariantes y fork (si hay `POLYGON_RPC_URL`) | `forge test` |
| `ci` | Igual, con 10.000 iteraciones de fuzz y los avisos tratados como errores | `FOUNDRY_PROFILE=ci forge test` |
| `upgrades` | Validación de upgrades con el plugin de OpenZeppelin y scripts de despliegue. Activa `ffi` (ejecutar comandos), **solo en este perfil** | `forge clean && FOUNDRY_PROFILE=upgrades forge test` |

## 5. Comandos habituales

```bash
forge build --sizes                  # compilar y ver tamaño de contratos (límite 24 KB)
forge test                           # todos los tests
forge test -vvvv --match-test test_ClaimPaysAndResets   # un test, con traza completa
FOUNDRY_PROFILE=ci forge test        # fuzzing intensivo (como en CI)
forge coverage --no-match-coverage '(test|script)/'     # cobertura de los contratos
forge test --gas-report              # coste de gas por función
forge snapshot                       # guarda el gas de cada test en .gas-snapshot
forge fmt                            # formatear
forge lint                           # linter con reglas de seguridad
slither . --config-file slither.config.json             # análisis estático
forge clean && FOUNDRY_PROFILE=upgrades forge test      # validación de upgrades (OpenZeppelin)
POLYGON_RPC_URL=<rpc> forge test --match-path "test/fork/*"   # tests contra Polygon mainnet
anvil                                # blockchain local en http://127.0.0.1:8545
cast call <addr> "balanceOf(address)(uint256)" <wallet> --rpc-url amoy   # leer de la cadena
```
