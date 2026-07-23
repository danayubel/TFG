#!/usr/bin/env bash
set -euo pipefail

ROOT=${ROOT:-/workspace}
CHANNEL=${CHANNEL:?CHANNEL is required}
ITERATIONS=${ITERATIONS:-30}
SLEEP_MS=${SLEEP_MS:-0}

export FABRIC_CFG_PATH="$ROOT/config"
export ORDERER_CA="$ROOT/config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt"
export CORE_PEER_LOCALMSPID=BuyerMSP
export CORE_PEER_MSPCONFIGPATH="$ROOT/config/crypto-config/peerOrganizations/buyer.etsi.com/users/Admin@buyer.etsi.com/msp"
export CORE_PEER_ADDRESS=peer0.buyer.etsi.com:7051
export CORE_PEER_TLS_ENABLED=true
export CORE_PEER_TLS_ROOTCERT_FILE="$ROOT/config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt"

OUT=/tmp/perf_times_ms.txt
: > "$OUT"

for i in $(seq 1 "$ITERATIONS"); do
  ACC=perf_cli_${i}_$(date +%s%3N)
  START=$(date +%s%3N)
  peer chaincode invoke -o orderer1.etsi.com:7050 --tls --cafile "$ORDERER_CA" -C "$CHANNEL" -n energy \
    --peerAddresses peer0.buyer.etsi.com:7051 --tlsRootCertFiles "$CORE_PEER_TLS_ROOTCERT_FILE" \
    --waitForEvent -c "{\"function\":\"RegisterAccount\",\"Args\":[\"$ACC\",\"buyer\",\"1000\"]}" >/dev/null 2>&1 || true
  END=$(date +%s%3N)
  echo $((END-START)) >> "$OUT"
  # Optional pacing: disabled by default. Uncomment for small think time.
  # awk -v ms="$SLEEP_MS" 'BEGIN{printf("%.3f", ms/1000)}' | xargs -r sleep
 done

 echo DONE: $(wc -l < "$OUT") samples
