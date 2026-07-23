# Benchmarks de rendimiento (Hyperledger Caliper)

Mide TPS y latencia de commit/consulta del chaincode `energy` sobre la red real desplegada
(los mismos 3 orgs + orderer Raft que usa `app/server.js`), reutilizando exactamente las
mismas identidades Admin y endpoints `localhost:PORT` que ya usa la aplicación web.

Complementa a `network/scripts/perf_runner.sh` (que mide el commit de `RegisterAccount` en
crudo contra `peer chaincode invoke`): Caliper añade carga controlada con varios workers en
paralelo, varias transacciones de negocio reales (no solo `RegisterAccount`) y un informe
HTML con percentiles de latencia y TPS por ronda.

## Requisitos

- La red debe estar arriba y el chaincode `energy` desplegado (ver `network/scripts/`).
- Node.js 18+ (ya usado por `app/`).
- **~1 GB libre de disco** para las dependencias de Caliper (`node_modules`, incluido el
  SDK de Fabric que se instala en el paso de "bind"). Comprueba `df -h /` antes de
  instalar — este proyecto ha llegado a quedarse sin espacio por imágenes de Docker
  acumuladas; si hace falta, `docker image prune` primero.

## Instalar y ejecutar

```bash
cd caliper
npm install
npx caliper bind --caliper-bind-sut fabric:2.2   # instala el SDK de Fabric que usa el conector (una sola vez)
npm run benchmark
```

Cada ejecución es segura de repetir contra la misma red: los IDs de cuenta/oferta de
`register-accounts` y `create-offers` incluyen un sufijo aleatorio por ejecución para no
chocar con los de una ejecución anterior; `buy-from-offer` reutiliza deliberadamente las
mismas cuentas/ofertas (tienen saldo/energía de sobra, así que no hace falta recrearlas).

Esto lanza 4 rondas contra la red real:

1. **register-accounts** — throughput de escritura sin contención (cuentas nuevas).
2. **create-offers** — throughput de escritura sin contención, ejercitando también el
   campo `sourceRef` (Garantía de Origen / lectura de contador).
3. **buy-from-offer** — throughput de escritura **con contención**: cada worker compra
   repetidamente contra su propia cuenta de comprador dedicada, así que varias
   transacciones en vuelo a la vez escriben el mismo saldo. **Es normal y esperado ver
   aquí una tasa de fallo alta con el motivo `MVCC_READ_CONFLICT`** — no es un bug, es el
   control de concurrencia optimista de Fabric rechazando transacciones que leyeron una
   versión de la cuenta que otra transacción concurrente ya había modificado, en vez de
   arriesgarse a corromper el saldo (compárese con el bug de auto-comercio corregido en
   `chaincode/energy/energy_test.go`, que sí corrompía el saldo — este mecanismo es
   precisamente lo que falló ahí y lo que aquí funciona como debería). El número de
   éxitos/fallos y el TPS efectivo son el dato real a citar en la memoria: cuantifica
   cuánto limita el rendimiento de escritura la contención sobre una misma cuenta u
   oferta popular, más allá de la capacidad bruta de los peers/orderer.
4. **list-open-offers** — throughput de consulta pura. El chaincode no tiene índices
   secundarios (full scan por prefijo de clave — ver `ANALYSIS.md`), así que esta ronda
   es la que hay que repetir después de acumular muchas ofertas para poner un número
   real a esa limitación ya documentada.

Al terminar, Caliper genera `report.html` en este directorio con TPS y latencias
(mín/máx/media/p50/p90/p95) por ronda.

### Resultado de referencia (red local de 3 peers, 2 workers, ~5 TPS por ronda)

| Ronda              | Éxito/Total | TPS  | Latencia media |
|---------------------|-------------|------|-----------------|
| register-accounts   | 40/40       | 5.2  | 0.83 s          |
| create-offers        | 40/40       | 5.2  | 0.83 s          |
| buy-from-offer        | 6/60        | 5.2  | 1.63 s (los que sí prosperan) |
| list-open-offers      | 202/202     | 10.1 | 0.01 s          |

La latencia media de escritura (~0.8 s) es básicamente el tiempo del ciclo Raft de
endorsement + ordering + commit de este despliegue; las consultas son ~80× más rápidas al
no pasar por el orderer. La caída a 6/60 en `buy-from-offer` es la contención MVCC descrita
arriba, no una limitación de capacidad del peer.

## Ajustar la carga

Las tasas en `benchconfig.yaml` (`test.workers.number`, `rateControl.opts.tps`,
`txNumber`/`txDuration`) están puestas deliberadamente bajas — es una red de 3 peers en
una máquina de desarrollo, no un clúster de producción. Sube los números progresivamente
y vigila que los peers no empiecen a rechazar transacciones antes de subirlos de golpe.

## Cómo está montado

- `networkconfig.yaml` — identidades Caliper (Admin de cada org, mismas rutas de
  certificado/clave que ya usa `server.js`) + qué chaincode/canal atacar.
- `connection-profile.yaml` — topología de red (peers/orderer, mismos puertos
  `localhost` que expone `docker-compose`), compartido por las 3 organizaciones.
- `workload/*.js` — un módulo por tipo de transacción, siguiendo la API estándar de
  Caliper (`WorkloadModuleBase` + `sendRequests`).
