# TFGv11 — Análisis completo del Marketplace de Energía Renovable

## Arquitectura General

El proyecto es un **TFG (Trabajo de Fin de Grado)** que implementa un marketplace descentralizado para compraventa de energía renovable usando blockchain. Tiene **tres capas**:

```
┌─────────────────────────────────────────────────────────┐
│  CAPA 1 – FRONTEND (app/public/index.html)              │
│  HTML/JS estático servido por Express + Vite (dev)      │
└────────────────────┬────────────────────────────────────┘
                     │ HTTP REST /api/*
┌────────────────────▼────────────────────────────────────┐
│  CAPA 2 – BACKEND (app/server.js)                       │
│  Node.js + Express + fabric-network SDK 2.2             │
│  Actúa como gateway hacia la red blockchain             │
└────────────────────┬────────────────────────────────────┘
                     │ gRPC + TLS (fabric-network)
┌────────────────────▼────────────────────────────────────┐
│  CAPA 3 – BLOCKCHAIN (Hyperledger Fabric 2.5.7)         │
│  3 orgs peer + 1 org orderer (3 nodos Raft)             │
│  Chaincode Go: chaincode/energy/energy.go               │
│  State DB: CouchDB por peer                             │
└─────────────────────────────────────────────────────────┘
```

---

## Red Blockchain (Fabric)

### Organizaciones y peers

| Organización       | MSP ID       | Peer                      | Puerto |
|--------------------|--------------|---------------------------|--------|
| buyer.etsi.com     | `BuyerMSP`   | peer0.buyer.etsi.com      | 7051   |
| seller.etsi.com    | `SellerMSP`  | peer0.seller.etsi.com     | 8051   |
| client.etsi.com    | `ClientMSP`  | peer0.client.etsi.com     | 9051   |
| etsi.com (orderer) | `OrdererMSP` | orderer1/2/3.etsi.com     | 7050/8050/9050 |

- Canal único: **`marketplace`**
- Consensus: **etcdraft** (3 nodos Raft, tolerante a 1 fallo)
- TLS habilitado **end-to-end**
- CouchDB como World State (permite rich queries en el futuro)
- Política de endorsement: `OR(BuyerMSP.peer, SellerMSP.peer, ClientMSP.peer)` → basta **1 peer de cualquier org**

### Material criptográfico

Generado con `cryptogen` (herramienta de desarrollo, no Fabric-CA):
- Ubicación: `config/crypto-config/`
- Enlace simbólico: `network/crypto-config` → `config/crypto-config`

---

## Chaincode (`chaincode/energy/energy.go`)

### Modelo de datos (World State)

Todos los objetos se serializan como JSON en el ledger con prefijos de clave:

| Tipo      | Clave en ledger | Campos clave                                                                 |
|-----------|-----------------|------------------------------------------------------------------------------|
| `Account` | `acct:<id>`     | ID, role, balanceCents (int64), ownerMsp                                     |
| `Offer`   | `offer:<id>`    | seller, energyType, amountKWh, remainingKWh, priceCentsPerKWh, status        |
| `Demand`  | `demand:<id>`   | requester, energyType, amountKWh, remainingKWh, maxPriceCentsPerKWh, status  |
| `Trade`   | `trade:<id>`    | offerId, demandId, kWh, unitPriceCents, totalCents, buyer, seller, status=SETTLED |

### Roles y permisos

- **`buyer`** → puede comprar (`BuyFromOffer`, `CreateDemand`)
- **`seller`** → puede vender (`CreateOffer`)
- **`client`** → rol dual: puede tanto comprar como vender
- **`ownerMSP`**: el MSP del invocador se graba en la cuenta al registrarla. Todas las operaciones sensibles verifican que `invokerMSP == account.ownerMSP`

### Flujos de trading

**Flujo 1 — Compra directa** (`BuyFromOffer`):
```
Seller crea Offer (status=open)
  → Buyer llama BuyFromOffer(offerId, buyerAccountId, kWh)
    → Se descuenta balance del buyer
    → Se acredita balance del seller
    → Offer.remainingKWh -= kWh; si llega a 0 → status="filled"
    → Se crea Trade (status=SETTLED, ID = TxID de Fabric)
```

**Flujo 2 — Matching oferta/demanda** (`MatchOfferDemand`):
```
Seller crea Offer (status=open)
Buyer crea Demand (status=open, maxPrice >= offer.price)
  → Cualquier actor llama MatchOfferDemand(tradeId, offerId, demandId, kWh)
    → Verifica: energyType coincide, currency coincide, offerPrice <= demandMaxPrice
    → Liquida igual que BuyFromOffer + actualiza ambos RemainingKWh
    → Trade tiene DemandID además de OfferID
```

**Flujo 3 — Auto-fulfillment** (lógica en `server.js`):
```
POST /api/demand
  → Crea demand en chaincode
  → server.js busca automáticamente ListOpenOffers compatibles
  → Llama BuyFromOffer por cada oferta válida (ordena por precio ascendente)
  → Intenta cubrir el máximo de kWh posible
```

### Validaciones del chaincode

- Monedas válidas: solo `EUR` (mapa `allowedCurrencies`)
- Energías válidas: `eolic`, `photovoltaic`, `hydro`, `biomass`
- Cantidades monetarias en **céntimos** (int64), nunca decimales
- Todas las listas (`ListOpenOffers`, `ListOpenDemands`, etc.) hacen **full scan** del ledger filtrando por prefijo de clave — sin índices secundarios

### Eventos emitidos por el chaincode

`AccountRegistered`, `OfferCreated`, `OfferCanceled`, `OfferUpdated`, `OfferDeleted`,
`DemandCreated`, `DemandCanceled`, `DemandUpdated`, `DemandDeleted`,
`TradeExecuted`, `TradeCreated`, `AccountDeleted`

---

## Backend (`app/server.js`)

### Conexión a Fabric

- Usa **`fabric-network` SDK v2.2** (Node.js, ESM)
- Para cada petición HTTP, crea un `Gateway` efímero con identidad `Admin@<org>` leída directamente del filesystem (`config/crypto-config/`)
- La identidad usada depende del **rol inferido de la cuenta**:
  - `buyer` → firma como `Admin@buyer.etsi.com` (BuyerMSP)
  - `seller` → firma como `Admin@seller.etsi.com` (SellerMSP)
  - `client` → firma como `Admin@client.etsi.com` (ClientMSP)
- `submit(role, fcn, ...args)` → transacciones de escritura (endorse + order + commit)
- `evaluate(role, fcn, ...args)` → consultas de solo lectura (sin ordenación)

### Registro de cuentas en memoria

El servidor mantiene un `Map` en memoria (`KNOWN_ACCOUNTS`) con las cuentas conocidas y sus roles.
Al arrancar registra automáticamente `buyer1`, `seller1`, `client1` en la blockchain si no existen.

### Purga al arranque

Al iniciar, `purgeMarketplace()` elimina/cancela todas las offers y demands abiertas que quedaran
de sesiones anteriores. Configurable con `SKIP_PURGE=1`.

### Variables de entorno

| Variable         | Por defecto  | Efecto                                      |
|------------------|--------------|---------------------------------------------|
| `PORT`           | `5173`       | Puerto del servidor HTTP                    |
| `CHANNEL`        | `marketplace`| Canal Fabric                                |
| `CC_NAME`        | `energy`     | Nombre del chaincode                        |
| `DISCOVERY`      | `0`          | Service discovery de Fabric                 |
| `LOG_HTTP`       | `0`          | Logs HTTP de Morgan                         |
| `LOG_GATEWAY`    | `0`          | Logs de conexión gateway                    |
| `SKIP_PURGE`     | `0`          | Omitir purga al arrancar                    |
| `QUIET_DEFAULTS` | `0`          | No registrar cuentas por defecto            |

### API REST completa

| Método | Ruta                        | Función chaincode           |
|--------|-----------------------------|-----------------------------|
| GET    | `/api/balance/:id`          | `GetBalance`                |
| GET    | `/api/accounts`             | (in-memory)                 |
| POST   | `/api/account`              | `RegisterAccount`           |
| DELETE | `/api/account/:id`          | `DeleteAccount`             |
| POST   | `/api/offer`                | `CreateOffer`               |
| GET    | `/api/offers/open`          | `ListOpenOffers`            |
| GET    | `/api/offer/:id`            | `ReadOffer`                 |
| DELETE | `/api/offer/:id`            | `DeleteOffer`               |
| GET    | `/api/offers/history/:id`   | `GetOfferHistory`           |
| POST   | `/api/demand`               | `CreateDemand` + auto-fill  |
| GET    | `/api/demands/open`         | `ListOpenDemands`           |
| GET    | `/api/demand/:id`           | `ReadDemand`                |
| DELETE | `/api/demand/:id`           | `DeleteDemand`              |
| POST   | `/api/demand/cancel`        | `CancelDemand`              |
| POST   | `/api/buy`                  | `BuyFromOffer`              |
| POST   | `/api/match`                | `MatchOfferDemand`          |
| GET    | `/api/trade/:id`            | `ReadTrade`                 |
| GET    | `/api/trades/byAccount/:id` | `ListTradesByAccount`       |
| GET    | `/api/trades/history/:id`   | `GetTradeHistory`           |
| GET    | `/api/capabilities`         | (introspección)             |
| GET    | `/api/metadata`             | `org.hyperledger.fabric:GetMetadata` |

---

## Flujo de despliegue completo

```bash
# 1. Instalar Go 1.20.12 + binarios Fabric 2.5.7 + imágenes Docker
./network/scripts/00_prereqs.sh

# 2. Generar crypto material (MSP, TLS) + artefactos de canal
./network/scripts/10_generate_artifacts.sh

# 3. Levantar contenedores (orderers x3, peers x3, couchdb x3)
docker compose -f network/docker/docker-compose.yaml \
               -f network/docker/docker-compose.override.yaml up -d

# 4. Crear canal 'marketplace' y unir los 3 peers
SKIP_ANCHORS=1 ./network/scripts/30_create_channel.sh

# 5. Empaquetar, instalar, aprobar (las 3 orgs) y commitear chaincode
./network/scripts/40_deploy_chaincode.sh

# 6. Prueba rápida de chaincode (flujo seller→buyer)
./network/scripts/50_invoke_query.sh

# 7. Iniciar app Node.js
cd app && node server.js
# Acceder en http://localhost:5173

# --- Apagar todo ---
docker compose -f network/docker/docker-compose.yaml down -v
rm -rf network/crypto-config network/artifacts
```

### Actualizar chaincode (re-deploy)

```bash
CC_VERSION=3.0 ./network/scripts/40_deploy_chaincode.sh
# El script detecta el CC_SEQUENCE actual y auto-incrementa
```

### Invocar chaincode directamente (contenedor `tools`)

```bash
docker exec tools bash -lc "
  export CORE_PEER_LOCALMSPID=BuyerMSP
  export CORE_PEER_MSPCONFIGPATH=/workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/users/Admin@buyer.etsi.com/msp
  export CORE_PEER_ADDRESS=peer0.buyer.etsi.com:7051
  export CORE_PEER_TLS_ROOTCERT_FILE=/workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt
  export CORE_PEER_TLS_ENABLED=true
  peer chaincode invoke -C marketplace -n energy \
    --orderer orderer1.etsi.com:7050 --tls \
    --cafile /workspace/config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt \
    -c '{\"function\":\"Contract:RegisterAccount\",\"Args\":[\"buyer1\",\"buyer\",\"100000\"]}'"
```

---

## Puntos críticos a conocer

1. **Todas las funciones del chaincode se invocan con prefijo `Contract:`** → convención de `contractapi`

2. **Los balances son siempre en céntimos de euro** (int64). 100 EUR = 10000 centavos. Nunca usar floats.

3. **No hay índices secundarios** — `ListOpenOffers`, `ListOpenDemands`, `ListTradesByAccount` hacen full scan. Funcional para dev, no escalable en producción.

4. **La autorización es a nivel de MSP**, no de usuario individual. Cualquier identidad del mismo MSP puede operar sobre una cuenta de esa org.

5. **El chaincode no tiene `Init`/`InitLedger`** — el estado inicial se crea llamando a `RegisterAccount` desde el servidor o los scripts.

6. **`BuyFromOffer` usa `ctx.GetStub().GetTxID()` como tradeId** — el ID del trade coincide con el TxID de Fabric.

7. **`MatchOfferDemand` requiere que el invocador sea de la MSP del comprador** (no del vendedor).

8. **`connection.json` tiene fallback hardcodeado en `server.js`** — si el archivo falta o está vacío, el backend genera un perfil estático apuntando a `localhost`.

9. **`KNOWN_ACCOUNTS` se pierde al reiniciar** — los roles de cuentas son solo en memoria. Si reinicias el servidor, las cuentas registradas on-chain siguen existiendo pero el servidor no sabe su rol (las trata como `client` por defecto).
