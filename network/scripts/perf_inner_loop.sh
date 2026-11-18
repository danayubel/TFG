#!/usr/bin/env bash
# Se ejecuta dentro del contenedor tools (lo copia perf_runner.sh).
# Lanza ITERATIONS registros de cuenta con --waitForEvent y guarda el tiempo de cada uno en ms.
set -euo pipefail

ROOT=${ROOT:-/workspace}
CHANNEL=${CHANNEL:?Falta CHANNEL}
ITERATIONS=${ITERATIONS:-30}
SLEEP_MS=${SLEEP_MS:-0}

ORGS="$ROOT/config/crypto-config/peerOrganizations"
export FABRIC_CFG_PATH="$ROOT/config"
export ORDERER_CA="$ROOT/config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt"
export CORE_PEER_LOCALMSPID=BuyerMSP
export CORE_PEER_MSPCONFIGPATH="$ORGS/buyer.etsi.com/users/Admin@buyer.etsi.com/msp"
export CORE_PEER_ADDRESS=peer0.buyer.etsi.com:7051
export CORE_PEER_TLS_ENABLED=true
export CORE_PEER_TLS_ROOTCERT_FILE="$ORGS/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt"

OUT=/tmp/perf_times_ms.txt
: > "$OUT"

# Se piden endosos a los tres peers: la política del canal exige mayoría (2 de 3)
for i in $(seq 1 "$ITERATIONS"); do
  ACC=perf_cli_${i}_$(date +%s%3N)
  START=$(date +%s%3N)
  peer chaincode invoke -o orderer1.etsi.com:7050 --ordererTLSHostnameOverride orderer1.etsi.com --tls --cafile "$ORDERER_CA" -C "$CHANNEL" -n energy \
    --peerAddresses peer0.buyer.etsi.com:7051 --tlsRootCertFiles "$ORGS/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt" \
    --peerAddresses peer0.seller.etsi.com:8051 --tlsRootCertFiles "$ORGS/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt" \
    --peerAddresses peer0.client.etsi.com:9051 --tlsRootCertFiles "$ORGS/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt" \
    --waitForEvent -c "{\"function\":\"Contract:RegisterAccount\",\"Args\":[\"$ACC\",\"buyer\",\"1000\"]}" >/dev/null 2>&1 || true
  END=$(date +%s%3N)
  echo $((END-START)) >> "$OUT"
  # Pausa opcional entre invocaciones (SLEEP_MS)
  if [[ "$SLEEP_MS" -gt 0 ]]; then sleep "$(awk -v ms="$SLEEP_MS" 'BEGIN{printf("%.3f", ms/1000)}')"; fi
done

echo "Hecho: $(wc -l < "$OUT") muestras"
