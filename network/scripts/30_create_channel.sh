#!/usr/bin/env bash
# 30_create_channel.sh
# Crea el canal y une a los 3 peers usando el contenedor 'tools'.
set -euo pipefail

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }
fail(){ echo -e "${RED}✗${NC} $*"; exit 1; }
VERBOSE="${VERBOSE:-0}"
run(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@"; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
ARTIFACTS_DIR="$ROOT/network/artifacts"
CHANNEL_NAME="${CHANNEL_NAME:-marketplace}"
ORDERER_HOST="orderer1.etsi.com"
ORDERER_ADDR="$ORDERER_HOST:7050"

[[ -f "$ARTIFACTS_DIR/$CHANNEL_NAME.tx" ]] || fail "Falta $ARTIFACTS_DIR/$CHANNEL_NAME.tx (ejecuta 10_generate_artifacts.sh)"

# Detecta el CA correcto del orderer usando rutas vistas desde 'tools'
ORDERER_CAFILE=""
for cand in \
  "/workspace/config/crypto-config/ordererOrganizations/etsi.com/msp/tlscacerts/tlsca.etsi.com-cert.pem" \
  "/workspace/config/crypto-config/ordererOrganizations/etsi.com/tlsca/tlsca.etsi.com-cert.pem" \
  "/workspace/config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt"; do
  if docker exec tools bash -lc "test -f $cand" >/dev/null 2>&1; then
    ORDERER_CAFILE="$cand"; break
  fi
done
[[ -n "$ORDERER_CAFILE" ]] || fail "No encuentro CA del orderer dentro de 'tools'"

# Asegura que 'tools' resuelve los nombres (silencioso)
if [[ -f "$ROOT/network/scripts/10_patch_hosts.sh" ]]; then
  if [[ "$VERBOSE" = "1" ]]; then
    bash "$ROOT/network/scripts/10_patch_hosts.sh" || true
  else
    bash "$ROOT/network/scripts/10_patch_hosts.sh" >/dev/null 2>&1 || true
  fi
fi

peer_exec(){
  local mspid="$1"; shift
  local orgdom="$1"; shift
  local addr="$1"; shift
  local tlsroot="$1"; shift
  local cmd="$*"
  docker exec tools bash -lc "export CORE_PEER_LOCALMSPID='$mspid'; \
    export CORE_PEER_MSPCONFIGPATH='/workspace/config/crypto-config/peerOrganizations/$orgdom/users/Admin@$orgdom/msp'; \
    export CORE_PEER_TLS_ENABLED=true; \
    ${addr:+export CORE_PEER_ADDRESS='$addr';} \
    ${tlsroot:+export CORE_PEER_TLS_ROOTCERT_FILE='$tlsroot';} \
    $cmd"
}

ok_block="$ARTIFACTS_DIR/${CHANNEL_NAME}.block"
rm -f "$ok_block"

# 1) Detectar si ya existe el canal (fetch 0)
say "Canal: comprobar existencia"
set +e
peer_exec BuyerMSP buyer.etsi.com "" "" \
  "peer channel fetch 0 /artifacts/$CHANNEL_NAME.block -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST -c $CHANNEL_NAME --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1"
fetch_rc=$?
set -e
if [[ $fetch_rc -eq 0 && -s "$ok_block" ]]; then
  ok "Canal ya creado"
else
  # 2) Crear canal con reintentos (silencioso)
  say "Canal: crear"
  retries=8; delay=2
  for i in $(seq 1 $retries); do
    set +e
    out=$(peer_exec BuyerMSP buyer.etsi.com "" "" \
      "peer channel create -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST -c $CHANNEL_NAME -f /artifacts/$CHANNEL_NAME.tx --outputBlock /artifacts/$CHANNEL_NAME.block --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1" 2>&1)
    rc=$?
    set -e
    if [[ $rc -eq 0 && -s "$ok_block" ]]; then ok "Canal creado"; break; fi
    if echo "$out" | grep -q "existing channel"; then
      warn "El canal ya existía"
      peer_exec BuyerMSP buyer.etsi.com "" "" \
        "peer channel fetch 0 /artifacts/$CHANNEL_NAME.block -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST -c $CHANNEL_NAME --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1" || true
      [[ -s "$ok_block" ]] && break
    fi
    warn "Reintento $i/$retries"; sleep "$delay"
  done
  [[ -s "$ok_block" ]] || fail "No se pudo crear el canal"
fi

say "Peers: unir al canal"
join_idempotent(){
  local mspid="$1" orgdom="$2" addr="$3" tlsroot="$4"
  set +e
  out=$(peer_exec "$mspid" "$orgdom" "$addr" "$tlsroot" \
    "peer channel join -b /artifacts/$CHANNEL_NAME.block 2>&1")
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    if echo "$out" | grep -qi "already exists"; then
      warn "$orgdom ya unido"
    else
      fail "Fallo uniendo $orgdom"
    fi
  else
    ok "$orgdom unido"
  fi
}
join_idempotent BuyerMSP buyer.etsi.com peer0.buyer.etsi.com:7051 /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt
join_idempotent SellerMSP seller.etsi.com peer0.seller.etsi.com:8051 /workspace/config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt
join_idempotent ClientMSP client.etsi.com peer0.client.etsi.com:9051 /workspace/config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt

say "Anchors: actualizar"
set +e
peer_exec BuyerMSP buyer.etsi.com peer0.buyer.etsi.com:7051 /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt \
  "peer channel update -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST -c $CHANNEL_NAME -f /artifacts/BuyerMSPanchors.tx --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1"
peer_exec SellerMSP seller.etsi.com peer0.seller.etsi.com:8051 /workspace/config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt \
  "peer channel update -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST -c $CHANNEL_NAME -f /artifacts/SellerMSPanchors.tx --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1"
peer_exec ClientMSP client.etsi.com peer0.client.etsi.com:9051 /workspace/config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt \
  "peer channel update -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST -c $CHANNEL_NAME -f /artifacts/ClientMSPanchors.tx --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1"
set -e
ok "Listo"