# Pruebas de rendimiento con Hyperledger Caliper

Mide el throughput (TPS) y la latencia del chaincode `energy` sobre la red desplegada.
Usa las mismas identidades Admin y los mismos puertos `localhost` que `app/server.js`.

Es independiente de `network/scripts/perf_runner.sh`, que solo mide la latencia de commit
de `RegisterAccount` con `peer chaincode invoke`.

## Requisitos

- Red levantada y chaincode `energy` desplegado (scripts de `network/scripts/`).
- Node.js 18 o superior.
- Alrededor de 1 GB libre en disco para `node_modules`.

## Instalación y ejecución

```bash
cd caliper
npm install
npx caliper bind --caliper-bind-sut fabric:2.2   # solo la primera vez
npm run benchmark
```

Se puede repetir sobre la misma red: las tres rondas de escritura usan un sufijo aleatorio en
los IDs que crean. `buy-from-offer` reutiliza sus cuentas compradoras (tienen saldo de sobra).

## Rondas

1. `register-accounts`: escritura sin claves compartidas (cuentas nuevas).
2. `create-offers`: escritura sin claves compartidas, con el campo `sourceRef`.
3. `buy-from-offer`: escritura con contención. Todas las compras pagan a `seller1` y cada
   worker usa siempre su misma cuenta compradora, así que muchas transacciones fallan con
   `MVCC_READ_CONFLICT`. Es lo que se espera de Fabric en este caso.
4. `list-open-offers`: consulta de solo lectura. Recorre todas las ofertas (el rango de claves
   `offer:`) porque no hay índices secundarios.

Al terminar se genera `report.html` con TPS y latencias por ronda.

## Resultados de referencia (2 workers, unos 5 TPS por ronda)

| Ronda             | Éxito/Total | TPS  | Latencia media |
|-------------------|-------------|------|----------------|
| register-accounts | 40/40       | 5,2  | 0,86 s         |
| create-offers     | 40/40       | 5,2  | 0,85 s         |
| buy-from-offer    | 6/60        | 5,2  | 1,65 s         |
| list-open-offers  | 202/202     | 10,1 | 0,01 s         |

## Ajustar la carga

Las tasas están en `benchconfig.yaml` (`test.workers.number`, `rateControl.opts.tps`,
`txNumber` y `txDuration`). Están puestas bajas a propósito porque toda la red corre en una
sola máquina; conviene subirlas poco a poco.

## Ficheros

- `networkconfig.yaml`: identidades (Admin de cada organización) y canal/chaincode.
- `connection-profile.yaml`: peers y orderer, compartido por las tres organizaciones.
- `workload/*.js`: un módulo por tipo de transacción.
