#!/usr/bin/env bash
set -euo pipefail

# --- Modo checklist (salida mínima) ---
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }
VERBOSE="${VERBOSE:-0}"
run(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@"; }

# --- Parámetros ---
export TIMEOUT=${TIMEOUT:-10}
export WAIT_FOR_PEERS=${WAIT_FOR_PEERS:-1}
CHANNEL="${CHANNEL:-marketplace}"
CC_NAME="${CC_NAME:-energy}"
SELLER_ACC="${SELLER_ACC:-seller1}"
BUYER_ACC="${BUYER_ACC:-buyer1}"
OFFER_TECH="${OFFER_TECH:-photovoltaic}"
OFFER_CURR="${OFFER_CURR:-EUR}"
OFFER_KWH="${OFFER_KWH:-100}"
OFFER_PRICE="${OFFER_PRICE:-125}"
BUY_AMOUNT="${BUY_AMOUNT:-50}"

say "Esperando peers…"
run "$(dirname "$0")/25_wait_peers.sh" >/dev/null
ok "Peers listos"

say "Flujo marketplace (canal $CHANNEL, cc $CC_NAME)"

# Ejecuta todo dentro del contenedor tools, con salida concisa
run docker exec \
  -e CHANNEL="$CHANNEL" \
  -e CC_NAME="$CC_NAME" \
  -e SELLER_ACC="$SELLER_ACC" \
  -e BUYER_ACC="$BUYER_ACC" \
  -e OFFER_TECH="$OFFER_TECH" \
  -e OFFER_CURR="$OFFER_CURR" \
  -e OFFER_KWH="$OFFER_KWH" \
  -e OFFER_PRICE="$OFFER_PRICE" \
  -e BUY_AMOUNT="$BUY_AMOUNT" \
  tools bash -lc '
set -euo pipefail
ORGS=/organizations

# Colores mínimos dentro del contenedor
GREEN="\033[0;32m"; YELLOW="\033[1;33m"; BLUE="\033[0;34m"; NC="\033[0m"
say(){ echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }

# Detectar CA del orderer (preferimos tls/ca.crt)
if [[ -f "$ORGS/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt" ]]; then
  export ORDERER_CA="$ORGS/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt"
elif [[ -f "$ORGS/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/msp/tlscacerts/tlsca.etsi.com-cert.pem" ]]; then
  export ORDERER_CA="$ORGS/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/msp/tlscacerts/tlsca.etsi.com-cert.pem"
else
  echo "No encuentro ORDERER_CA"; exit 1
fi

setPeer(){
  case $1 in
    buyer) MSP=BuyerMSP; BASE=buyer.etsi.com; PORT=7051;;
    seller) MSP=SellerMSP; BASE=seller.etsi.com; PORT=8051;;
    client) MSP=ClientMSP; BASE=client.etsi.com; PORT=9051;;
  esac
  export CORE_PEER_LOCALMSPID=$MSP \
         CORE_PEER_MSPCONFIGPATH=$ORGS/peerOrganizations/$BASE/users/Admin@$BASE/msp \
         CORE_PEER_ADDRESS=peer0.$BASE:$PORT \
         CORE_PEER_TLS_ROOTCERT_FILE=$ORGS/peerOrganizations/$BASE/peers/peer0.$BASE/tls/ca.crt \
         CORE_PEER_TLS_ENABLED=true
}

invoke(){
  # invoke <org> <cmd...>
  local who="$1"; shift
  setPeer "$who"
  local i rc out
  for i in 1 2 3; do
    set +e
    out=$("$@" 2>&1 >/dev/null)
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then return 0; fi
    sleep 1
  done
  # Si falla tras reintentos, mostramos el error real (conciso)
  echo "$out" >&2
  return $rc
}

CHANNEL=${CHANNEL:-marketplace}
CC_NAME=${CC_NAME:-energy}
SELLER_ACC=${SELLER_ACC:-seller1}
BUYER_ACC=${BUYER_ACC:-buyer1}
OFFER_TECH=${OFFER_TECH:-photovoltaic}
OFFER_CURR=${OFFER_CURR:-EUR}
OFFER_KWH=${OFFER_KWH:-100}
OFFER_PRICE=${OFFER_PRICE:-125}
BUY_AMOUNT=${BUY_AMOUNT:-50}
OFFER_ID="offerEUR_$(date +%s)"

# Si la cuenta ya existe (segunda ejecución), se reutiliza en lugar de mostrar el error.
existed(){ if grep -q "exists" /tmp/_reg.err; then say "La cuenta $1 ya existía; se reutiliza"; else cat /tmp/_reg.err >&2; fi; }

say "Registro de cuentas ($SELLER_ACC, $BUYER_ACC)"
invoke seller peer chaincode invoke -o orderer1.etsi.com:7050 --ordererTLSHostnameOverride orderer1.etsi.com --tls --cafile "$ORDERER_CA" \
  -C "$CHANNEL" -n "$CC_NAME" \
  --peerAddresses peer0.buyer.etsi.com:7051 --tlsRootCertFiles $ORGS/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt \
  --peerAddresses peer0.seller.etsi.com:8051 --tlsRootCertFiles $ORGS/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt \
  --peerAddresses peer0.client.etsi.com:9051 --tlsRootCertFiles $ORGS/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt \
  -c "{\"function\":\"Contract:RegisterAccount\",\"Args\":[\"$SELLER_ACC\",\"seller\",\"0\"]}" --waitForEvent 2>/tmp/_reg.err || existed "$SELLER_ACC"
invoke buyer peer chaincode invoke -o orderer1.etsi.com:7050 --ordererTLSHostnameOverride orderer1.etsi.com --tls --cafile "$ORDERER_CA" \
  -C "$CHANNEL" -n "$CC_NAME" \
  --peerAddresses peer0.buyer.etsi.com:7051 --tlsRootCertFiles $ORGS/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt \
  --peerAddresses peer0.seller.etsi.com:8051 --tlsRootCertFiles $ORGS/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt \
  --peerAddresses peer0.client.etsi.com:9051 --tlsRootCertFiles $ORGS/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt \
  -c "{\"function\":\"Contract:RegisterAccount\",\"Args\":[\"$BUYER_ACC\",\"buyer\",\"200000\"]}" --waitForEvent 2>/tmp/_reg.err || existed "$BUYER_ACC"
ok "Cuentas registradas"

say "Crear oferta $OFFER_ID ($OFFER_KWH kWh de $OFFER_TECH a $OFFER_PRICE céntimos/kWh, $OFFER_CURR)"
invoke seller peer chaincode invoke -o orderer1.etsi.com:7050 --ordererTLSHostnameOverride orderer1.etsi.com --tls --cafile "$ORDERER_CA" \
  -C "$CHANNEL" -n "$CC_NAME" \
  --peerAddresses peer0.buyer.etsi.com:7051 --tlsRootCertFiles $ORGS/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt \
  --peerAddresses peer0.seller.etsi.com:8051 --tlsRootCertFiles $ORGS/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt \
  --peerAddresses peer0.client.etsi.com:9051 --tlsRootCertFiles $ORGS/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt \
  -c "{\"function\":\"Contract:CreateOffer\",\"Args\":[\"$OFFER_ID\",\"$SELLER_ACC\",\"$OFFER_TECH\",\"$OFFER_CURR\",\"$OFFER_KWH\",\"$OFFER_PRICE\",\"\"]}" --waitForEvent
ok "Oferta creada"

say "Compra $BUY_AMOUNT kWh de $OFFER_ID"
invoke buyer peer chaincode invoke -o orderer1.etsi.com:7050 --ordererTLSHostnameOverride orderer1.etsi.com --tls --cafile "$ORDERER_CA" \
  -C "$CHANNEL" -n "$CC_NAME" \
  --peerAddresses peer0.buyer.etsi.com:7051 --tlsRootCertFiles $ORGS/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt \
  --peerAddresses peer0.seller.etsi.com:8051 --tlsRootCertFiles $ORGS/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt \
  --peerAddresses peer0.client.etsi.com:9051 --tlsRootCertFiles $ORGS/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt \
  -c "{\"function\":\"Contract:BuyFromOffer\",\"Args\":[\"$OFFER_ID\",\"$BUYER_ACC\",\"$BUY_AMOUNT\"]}" --waitForEvent
ok "Compra realizada"

# Consultas concisas
get_q(){ set +e; out=$(peer chaincode query -C "$CHANNEL" -n "$CC_NAME" -c "$1" 2>/dev/null); rc=$?; set -e; echo "$out"; return $rc; }

setPeer buyer;  BUYER_BAL=$(get_q "{\"function\":\"Contract:GetBalance\",\"Args\":[\"$BUYER_ACC\"]}")
setPeer seller; SELLER_BAL=$(get_q "{\"function\":\"Contract:GetBalance\",\"Args\":[\"$SELLER_ACC\"]}")
setPeer client; OFFER_JSON=$(get_q  "{\"function\":\"Contract:ReadOffer\",\"Args\":[\"$OFFER_ID\"]}")

say "Resultados"
echo "  - Balance $BUYER_ACC: $BUYER_BAL"
echo "  - Balance $SELLER_ACC: $SELLER_BAL"
echo "  - Oferta $OFFER_ID: ${OFFER_JSON:-no disponible}"

ok "Flujo marketplace completado"'

ok "Listo"

# Tip
warn "Para saltar la espera inicial: export WAIT_FOR_PEERS=0 (o ajusta TIMEOUT)"