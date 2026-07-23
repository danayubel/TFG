# Copilot Instructions — TFGv11 Energy Marketplace

## Project overview
Hyperledger Fabric 2.5.7 blockchain marketplace for renewable energy trading. Three layers:
1. **Chaincode** (`chaincode/energy/energy.go`) — Go, single file, `contractapi`
2. **Backend** (`app/server.js`) — Node.js + Express + `fabric-network` SDK 2.2 (ESM)
3. **Frontend** (`app/public/index.html`) — static HTML/JS served by Express

## Network topology
- 3 peer orgs: `BuyerMSP` (port 7051), `SellerMSP` (8051), `ClientMSP` (9051)
- 1 orderer org: `OrdererMSP` — 3 Raft nodes (ports 7050/8050/9050)
- Single channel: `marketplace`
- State DB: CouchDB per peer
- Endorsement policy: `OR(BuyerMSP.peer, SellerMSP.peer, ClientMSP.peer)`
- Crypto material at `config/crypto-config/` (generated with `cryptogen`)

## Chaincode conventions (`energy.go`)
- All public functions are called with **`Contract:` prefix** by SDK: `Contract:RegisterAccount`, `Contract:CreateOffer`, etc.
- Ledger key prefixes: `acct:`, `offer:`, `demand:`, `trade:`
- **All monetary values are int64 cents** (e.g. 10000 = 100.00 EUR). Never use floats.
- Valid energy types: `eolic`, `photovoltaic`, `hydro`, `biomass` (stored lowercase)
- Valid currencies: only `EUR` (stored uppercase via `normCurrency`)
- Authorization: `account.ownerMSP` is set at registration time to the invoker's MSP. All mutating operations verify `invokerMSP == account.ownerMSP`.
- Roles: `buyer` (buy only), `seller` (sell only), `client` (both buy and sell)
- `BuyFromOffer` auto-creates a Trade with `ID = ctx.GetStub().GetTxID()`
- `MatchOfferDemand` requires the invoker to be from the **buyer's** MSP
- Listing functions (`ListOpenOffers`, `ListOpenDemands`, etc.) do **full ledger scans** filtering by key prefix — no secondary indexes

## Backend conventions (`server.js`)
- Each HTTP request creates a **new ephemeral Gateway** (no connection pooling) using `Admin@<org>` identity from filesystem
- Role-to-MSP mapping: `buyer→BuyerMSP`, `seller→SellerMSP`, `client→ClientMSP`
- `submit(role, fcn, ...args)` — write transactions (endorse+order+commit)
- `evaluate(role, fcn, ...args)` — read-only queries (no ordering)
- In-memory `KNOWN_ACCOUNTS` Map tracks account roles; lost on server restart
- On startup: `purgeMarketplace()` clears all open offers/demands (disable with `SKIP_PURGE=1`)
- On startup (+2.5s delay): auto-registers `buyer1`, `seller1`, `client1` if not on-chain
- `POST /api/demand` triggers **auto-fulfillment**: after creating demand, server scans open offers and calls `BuyFromOffer` for compatible ones (sorted by price asc)

## Key environment variables
| Variable | Default | Effect |
|---|---|---|
| `PORT` | `5173` | HTTP server port |
| `CHANNEL` | `marketplace` | Fabric channel name |
| `CC_NAME` | `energy` | Chaincode name |
| `SKIP_PURGE` | `0` | Skip startup purge of open orders |
| `QUIET_DEFAULTS` | `0` | Skip auto-registration of default accounts |
| `LOG_HTTP` | `0` | Enable Morgan HTTP logs |
| `LOG_GATEWAY` | `0` | Log gateway connection details |

## Developer workflows

### Full network bootstrap
```bash
chmod +x network/scripts/*.sh
./network/scripts/00_prereqs.sh           # install Go 1.20.12 + Fabric 2.5.7 binaries/images
./network/scripts/10_generate_artifacts.sh # crypto + channel artifacts
docker compose -f network/docker/docker-compose.yaml -f network/docker/docker-compose.override.yaml up -d
SKIP_ANCHORS=1 ./network/scripts/30_create_channel.sh
./network/scripts/40_deploy_chaincode.sh
./network/scripts/50_invoke_query.sh      # smoke test
cd app && node server.js
```

### Redeploy chaincode after changes
```bash
CC_VERSION=3.0 ./network/scripts/40_deploy_chaincode.sh  # script auto-increments CC_SEQUENCE
```

### Teardown
```bash
docker compose -f network/docker/docker-compose.yaml down -v
rm -rf network/crypto-config network/artifacts
```

### Add PATH after prereqs
```bash
export PATH="$PATH:$HOME/fabric-samples/bin"
```

### Invoke chaincode directly (inside `tools` container)
```bash
docker exec tools bash -lc "
  export CORE_PEER_LOCALMSPID=BuyerMSP
  export CORE_PEER_MSPCONFIGPATH=/workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/users/Admin@buyer.etsi.com/msp
  export CORE_PEER_ADDRESS=peer0.buyer.etsi.com:7051
  export CORE_PEER_TLS_ROOTCERT_FILE=...
  export CORE_PEER_TLS_ENABLED=true
  peer chaincode invoke -C marketplace -n energy --orderer orderer1.etsi.com:7050 --tls --cafile <ca> \
    -c '{\"function\":\"Contract:RegisterAccount\",\"Args\":[\"buyer1\",\"buyer\",\"100000\"]}'"
```

## Key files
- `chaincode/energy/energy.go` — entire chaincode (single file, ~850 lines)
- `chaincode/energy/go.mod` — Go 1.20, module `energy`, vendored deps
- `app/server.js` — Express server + all Fabric gateway logic + REST API
- `config/configtx.yaml` — channel/org policies
- `config/crypto-config.yaml` — cryptogen topology
- `network/docker/docker-compose.yaml` — all containers
- `network/scripts/40_deploy_chaincode.sh` — lifecycle deploy (package→install→approve×3→commit)
- `network/artifacts/connection.json` — CCP used by SDK (generated; has fallback in server.js)

## Common pitfalls
- `go build` failing in chaincode: `export GOPROXY=https://proxy.golang.org,direct`
- If lifecycle hangs on approvals: verify `CORE_PEER_*` env vars match each org's MSP
- `connection.json` missing/empty: server.js has a hardcoded fallback static profile
- Port conflicts: orderer ports 7050/8050/9050, peer ports 7051/8051/9051
