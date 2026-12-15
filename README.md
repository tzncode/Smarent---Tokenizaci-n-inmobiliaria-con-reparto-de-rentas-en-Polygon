# Smarent

**Tokenización inmobiliaria con reparto de rentas en Polygon.**

Smart contracts para tokenizar un inmueble que pertenece a una SPV y repartir el alquiler entre los inversores en USDC.

- **Token de participación permisionado** inspirado en [ERC-3643](https://eips.ethereum.org/EIPS/eip-3643): solo inversores con KYC vigente pueden tener tokens, y cada transferencia pasa por reglas de compliance (máximo de titulares, máximo por inversor, lock-up, países bloqueados). La emisión tiene un tope fijo de participaciones.
- **Reparto del alquiler** proporcional a los tokens de cada inversor, con *pull payment*: cada uno retira lo suyo cuando quiere, con coste constante haya los inversores que haya.
- **Actualizable de forma segura**: proxies UUPS con almacenamiento ERC-7201, gobernados por una **Safe multisig a través de un timelock**. Un guardián puede pausar y revocar agentes al instante, pero nunca conceder poder.
- **Acciones de agente** exigidas por la regulación de valores: congelación total o parcial, transferencias forzadas y recuperación de wallets perdidas.

> ⚠️ Revisión interna completada ([docs/AUDITORIA.md](docs/AUDITORIA.md)). **Sin auditoría externa todavía**: no usar con fondos reales.

## Contratos

| Contrato | Descripción | Actualizable |
|---|---|---|
| [`IdentityRegistry`](src/IdentityRegistry.sol) | Lista blanca de inversores con KYC (país y caducidad; sin datos personales) | UUPS |
| [`PropertyCompliance`](src/PropertyCompliance.sol) | Reglas de la oferta, con códigos de restricción al estilo ERC-1404 | UUPS |
| [`PropertyToken`](src/PropertyToken.sol) | Token ERC-20 permisionado con funciones de agente y tope de emisión | UUPS |
| [`RentDistributor`](src/RentDistributor.sol) | Reparto del alquiler en USDC con acumulador por token | No (custodia el USDC) |
| `TimelockController` | Retraso obligatorio en toda acción de gobierno (OpenZeppelin) | No |

```mermaid
flowchart LR
    SAFE[Safe multisig] -- propone/ejecuta --> TL[Timelock]
    TL -- admin + upgrades --> REG[IdentityRegistry]
    TL -- admin + upgrades --> COMP[PropertyCompliance]
    TL -- admin + upgrades --> TOK[PropertyToken]
    SAFE -. guardián: pausa .-> TOK
    REG --- TOK
    COMP --- TOK
    TOK --- DIST[RentDistributor]
    DIST --- USDC[(USDC)]
```

Explicación detallada en [docs/ARQUITECTURA.md](docs/ARQUITECTURA.md).

## Inicio rápido

Requisitos: [Foundry](https://getfoundry.sh), Git y Node.js. Guía completa del entorno en [docs/SETUP.md](docs/SETUP.md).

```bash
git submodule update --init --recursive
npm ci
forge build
forge test
```

## Comandos

| Comando | Qué hace |
|---|---|
| `forge build --sizes` | Compila y muestra el tamaño de cada contrato |
| `forge test` | Tests unitarios, de fuzzing y de invariantes |
| `FOUNDRY_PROFILE=ci forge test` | Igual, con fuzzing intensivo (10.000 iteraciones) |
| `POLYGON_RPC_URL=<rpc> forge test --match-path "test/fork/*"` | Integración contra Polygon mainnet (USDC y Safe reales) |
| `forge clean && FOUNDRY_PROFILE=upgrades forge test` | Validación de seguridad de upgrades (OpenZeppelin) y del script de despliegue |
| `forge coverage --no-match-coverage '(test\|script)/'` | Cobertura de los contratos |
| `forge fmt && forge lint` | Formato y linter de seguridad |
| `slither . --config-file slither.config.json` | Análisis estático |

Despliegue, upgrades y emergencias: [docs/DESPLIEGUE.md](docs/DESPLIEGUE.md).

## Estado

- **135 tests**: unitarios, fuzzing, 9 invariantes (que incluyen upgrades por el timelock en mitad de secuencias aleatorias), fork de Polygon mainnet y validación de upgrades.
- Cobertura de los contratos: 99,7 % de líneas, 95,7 % de ramas y 100 % de funciones.
- Slither: 0 hallazgos altos; el resto, revisados y justificados. `forge lint` sin avisos pendientes.
- Revisión interna con OWASP SCSVS/SCSTG como marco y los procesos de Trail of Bits y OpenZeppelin: sin hallazgos críticos ni altos; el hallazgo medio está corregido.

## Estructura

```
src/                    Contratos
  interfaces/           Interfaces entre contratos
  utils/                Base común de los contratos actualizables (UUPS + roles)
script/                 Despliegue y propuesta de upgrades
  lib/                  Librería de despliegue compartida por scripts y tests
test/                   Tests unitarios, de gobierno y de fuzzing
  invariant/            Tests de invariantes y su handler
  fork/                 Integración contra Polygon mainnet
  upgrades/             Validación de upgrades y del script (perfil `upgrades`)
  mocks/                USDC simulado, token con comisión y versiones V2 del token
docs/                   Documentación
lib/                    Dependencias (submódulos): forge-std, OpenZeppelin Contracts y Contracts Upgradeable v5.7.0,
                        openzeppelin-foundry-upgrades
.vscode/                Configuración del IDE (extensiones, formato, tareas)
.github/workflows/      CI: formato, compilación, lint, tests, fork, validación de upgrades, cobertura y Slither
```

## Documentación

- [SETUP.md](docs/SETUP.md): entorno, IDE, cuentas y redes.
- [ARQUITECTURA.md](docs/ARQUITECTURA.md): contratos, gobierno, upgrades, flujos y decisiones de diseño.
- [SEGURIDAD.md](docs/SEGURIDAD.md): modelo de amenazas, buenas prácticas, herramientas y checklist de mainnet.
- [AUDITORIA.md](docs/AUDITORIA.md): informe de la revisión interna (hallazgos, checklist SCSVS, resultados).
- [DESPLIEGUE.md](docs/DESPLIEGUE.md): keystore, despliegue, upgrades, emergencias y operación con `cast`.
- [IDEAS.md](docs/IDEAS.md): otros casos de uso.

## Licencia

[MIT](LICENSE)
