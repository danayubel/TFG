#!/usr/bin/env bash
# 40_deploy_chaincode.sh
# Despliega el chaincode con el lifecycle, estilo checklist.
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
CC_NAME="${CC_NAME:-energy}"; CC_VERSION="${CC_VERSION:-2.0}"; CC_SEQUENCE="${CC_SEQUENCE:-}"  # dejar vacío para auto
CC_LABEL="${CC_NAME}_${CC_VERSION}"; CC_PATH_REL="${CC_PATH_REL:-chaincode/energy}"
CHANNEL_NAME="${CHANNEL_NAME:-marketplace}"; ORDERER_HOST="orderer1.etsi.com"; ORDERER_ADDR="$ORDERER_HOST:7050"
# Sin --signature-policy: el chaincode usa la política del canal (/Channel/Application/Endorsement,
# MAJORITY Endorsement en configtx.yaml), es decir, 2 de las 3 organizaciones.
# Se puede forzar otra con POLICY="OR('BuyerMSP.peer',...)".
POLICY_ARG=""
[[ -n "${POLICY:-}" ]] && POLICY_ARG="--signature-policy \"$POLICY\""

[[ -d "$ROOT/$CC_PATH_REL" ]] || { echo "No existe $ROOT/$CC_PATH_REL"; exit 1; }

peer_exec(){
  local mspid="$1"; shift; local orgdom="$1"; shift; local addr="$1"; shift; local tlsroot="$1"; shift; local cmd="$*"
  docker exec tools bash -lc "export CORE_PEER_LOCALMSPID='$mspid'; export CORE_PEER_MSPCONFIGPATH='/workspace/config/crypto-config/peerOrganizations/$orgdom/users/Admin@$orgdom/msp'; export CORE_PEER_TLS_ENABLED=true; ${addr:+export CORE_PEER_ADDRESS='$addr';} ${tlsroot:+export CORE_PEER_TLS_ROOTCERT_FILE='$tlsroot';} $cmd"
}

ORDERER_CAFILE=""
for cand in "/workspace/config/crypto-config/ordererOrganizations/etsi.com/msp/tlscacerts/tlsca.etsi.com-cert.pem" \
            "/workspace/config/crypto-config/ordererOrganizations/etsi.com/tlsca/tlsca.etsi.com-cert.pem" \
            "/workspace/config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt"; do
  if docker exec tools bash -lc "test -f $cand" >/dev/null 2>&1; then ORDERER_CAFILE="$cand"; break; fi
done
[[ -n "$ORDERER_CAFILE" ]] || { echo "No CA del orderer"; exit 1; }

# Paquete (reutiliza si existe)
PKG_TGZ="/artifacts/$CC_LABEL.tgz"
if docker exec tools bash -lc "test -s $PKG_TGZ" >/dev/null 2>&1; then
  warn "Paquete ya existe ($PKG_TGZ)"
else
  say "Empaquetando $CC_LABEL"
  docker exec tools bash -lc "peer lifecycle chaincode package $PKG_TGZ --path /workspace/$CC_PATH_REL --lang golang --label $CC_LABEL" >/dev/null 2>&1
  ok "Paquete creado"
fi

say "Instalando en peers"
install_one(){
  local mspid="$1" orgdom="$2" addr="$3" tlsroot="$4"
  if peer_exec "$mspid" "$orgdom" "$addr" "$tlsroot" "peer lifecycle chaincode install $PKG_TGZ >/dev/null 2>&1"; then ok "$orgdom instalado"; else warn "$orgdom ya tenía el paquete"; fi
}
install_one BuyerMSP buyer.etsi.com   peer0.buyer.etsi.com:7051   /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt
install_one SellerMSP seller.etsi.com peer0.seller.etsi.com:8051  /workspace/config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt
install_one ClientMSP client.etsi.com peer0.client.etsi.com:9051  /workspace/config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt

# PACKAGE_ID común (el primero que aparezca en cualquiera de los peers)
get_pkg(){ peer_exec "$1" "$2" "$3" "$4" "peer lifecycle chaincode queryinstalled" | sed -n "s/Package ID: \(.*${CC_LABEL}.*\), Label.*/\1/p" | head -n1 | tr -d '\r'; }
B_ID=$(get_pkg BuyerMSP buyer.etsi.com   peer0.buyer.etsi.com:7051   /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt)
S_ID=$(get_pkg SellerMSP seller.etsi.com peer0.seller.etsi.com:8051  /workspace/config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt)
C_ID=$(get_pkg ClientMSP client.etsi.com peer0.client.etsi.com:9051  /workspace/config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt)
PKG_ID=""
for cand in "$B_ID" "$S_ID" "$C_ID"; do
  if [[ -n "$cand" ]]; then PKG_ID="$cand"; break; fi
done
[[ -n "$PKG_ID" ]] && ok "PACKAGE_ID listo" || { echo "Sin PACKAGE_ID"; exit 1; }

COMMITTED_INFO=$(peer_exec BuyerMSP buyer.etsi.com peer0.buyer.etsi.com:7051 /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt "peer lifecycle chaincode querycommitted -C $CHANNEL_NAME -n $CC_NAME" 2>/dev/null || true)
CURRENT_SEQ=$(echo "$COMMITTED_INFO" | sed -n 's/.*Sequence: \([0-9]\+\).*/\1/p' | head -n1)
CURRENT_VERSION=$(echo "$COMMITTED_INFO" | sed -n 's/.*Version: \([^,]\+\),.*/\1/p' | head -n1)
# Determinar sequence objetivo: si no lo fijan, usar CURRENT_SEQ (o CURRENT_SEQ+1 si la versión cambió) o 1
if [[ -z "${CC_SEQUENCE}" ]]; then
  if [[ -n "${CURRENT_SEQ:-}" ]]; then
    if [[ "${CURRENT_VERSION:-}" != "$CC_VERSION" ]]; then
      TARGET_SEQ=$((CURRENT_SEQ + 1))
      warn "Versión cambió ($CURRENT_VERSION -> $CC_VERSION): auto-incrementando sequence a $TARGET_SEQ"
    else
      TARGET_SEQ="$CURRENT_SEQ"
    fi
  else
    TARGET_SEQ=1
  fi
else
  TARGET_SEQ="$CC_SEQUENCE"
fi

approve_all(){
  peer_exec BuyerMSP buyer.etsi.com   peer0.buyer.etsi.com:7051   /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt "peer lifecycle chaincode approveformyorg -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST --channelID $CHANNEL_NAME --name $CC_NAME --version $CC_VERSION --package-id '$PKG_ID' --sequence $1 $POLICY_ARG --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1"
  peer_exec SellerMSP seller.etsi.com peer0.seller.etsi.com:8051  /workspace/config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt "peer lifecycle chaincode approveformyorg -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST --channelID $CHANNEL_NAME --name $CC_NAME --version $CC_VERSION --package-id '$PKG_ID' --sequence $1 $POLICY_ARG --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1"
  peer_exec ClientMSP client.etsi.com peer0.client.etsi.com:9051  /workspace/config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt "peer lifecycle chaincode approveformyorg -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST --channelID $CHANNEL_NAME --name $CC_NAME --version $CC_VERSION --package-id '$PKG_ID' --sequence $1 $POLICY_ARG --tls --cafile $ORDERER_CAFILE >/dev/null 2>&1"
}

commit_def(){
  peer_exec BuyerMSP buyer.etsi.com peer0.buyer.etsi.com:7051 /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt "peer lifecycle chaincode commit -o $ORDERER_ADDR --ordererTLSHostnameOverride $ORDERER_HOST --channelID $CHANNEL_NAME --name $CC_NAME --version $CC_VERSION --sequence $1 $POLICY_ARG --tls --cafile $ORDERER_CAFILE --peerAddresses peer0.buyer.etsi.com:7051 --tlsRootCertFiles /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt --peerAddresses peer0.seller.etsi.com:8051 --tlsRootCertFiles /workspace/config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt --peerAddresses peer0.client.etsi.com:9051 --tlsRootCertFiles /workspace/config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt >/dev/null 2>&1"
}

if [[ -n "${CURRENT_SEQ:-}" && "$CURRENT_SEQ" -ge "$TARGET_SEQ" ]]; then
  warn "Definición ya comprometida (seq=$CURRENT_SEQ)"
else
  say "Aprobar definición (seq=$TARGET_SEQ)"
  approve_all "$TARGET_SEQ" && ok "Aprobado por las 3 orgs" || warn "Aprobación repetida"

  say "Commit definición"
  if commit_def "$TARGET_SEQ"; then
    ok "Commit hecho"
  else
    # Si falla por misma sequence, subimos sequence y reintentamos
    NEW_SEQ=$(( (${CURRENT_SEQ:-0}) + 1 ))
    warn "Commit falló con seq=$TARGET_SEQ, reintento con seq=$NEW_SEQ"
    approve_all "$NEW_SEQ"
    if commit_def "$NEW_SEQ"; then
      ok "Commit hecho (seq=$NEW_SEQ)"
      TARGET_SEQ="$NEW_SEQ"
    else
      warn "Commit ya estaba o falló"
    fi
  fi
fi

say "Metadata"
query_meta(){
  local mspid="$1" orgdom="$2" addr="$3" tlsroot="$4"
  peer_exec "$mspid" "$orgdom" "$addr" "$tlsroot" 'JSON="{\"Args\":[\"org.hyperledger.fabric:GetMetadata\"]}"; peer chaincode query -C '"$CHANNEL_NAME"' -n '"$CC_NAME"' -c "$JSON"' 2>/dev/null || true
}
META=""
for spec in \
  "BuyerMSP buyer.etsi.com peer0.buyer.etsi.com:7051 /workspace/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt" \
  "SellerMSP seller.etsi.com peer0.seller.etsi.com:8051 /workspace/config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt" \
  "ClientMSP client.etsi.com peer0.client.etsi.com:9051 /workspace/config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt"; do
  META=$(query_meta $spec); [[ -n "$META" ]] && break
done
[[ -n "$META" ]] && ok "Metadata OK" || warn "Metadata no disponible (continuo)"

ok "$CC_NAME@$CC_VERSION listo (seq $TARGET_SEQ)"