#!/usr/bin/env bash
# Medida sencilla de rendimiento de la red, independiente de Caliper.
# Saca: latencia de commit, cambios de líder Raft y uso de CPU/memoria antes y después.
set -euo pipefail

# Configuración
ORDERERS=(orderer1.etsi.com orderer2.etsi.com orderer3.etsi.com)
PEERS=(peer0.buyer.etsi.com peer0.seller.etsi.com peer0.client.etsi.com)
CHANNEL=marketplace
TOOLS=tools
ROOT_IN_TOOLS=/workspace
ITERATIONS=${ITERATIONS:-30}
SLEEP_BETWEEN_MS=${SLEEP_BETWEEN_MS:-200}
OUT_HOST_DIR=${OUT_HOST_DIR:-/tmp}
TIMES_FILE_HOST="$OUT_HOST_DIR/perf_times_ms.txt"
SORT_FILE_HOST="$OUT_HOST_DIR/perf_times_sorted_ms.txt"

log() { echo "[perf] $*"; }
hr() { printf '%*s\n' 60 '' | tr ' ' '-'; }

pre_stats() {
  log "Recursos antes de la prueba"
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' "${ORDERERS[@]}" "${PEERS[@]}"
}

post_stats() {
  log "Recursos después de la prueba"
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' "${ORDERERS[@]}" "${PEERS[@]}"
}

run_latency_loop() {
  log "Lanzando $ITERATIONS invocaciones de RegisterAccount con --waitForEvent"
  # El bucle se copia al contenedor tools y se ejecuta allí (evita problemas con las comillas)
  docker cp "${BASH_SOURCE[0]%/*}/perf_inner_loop.sh" "$TOOLS":/tmp/_perf_loop.sh
  docker exec \
    -e ROOT="$ROOT_IN_TOOLS" \
    -e CHANNEL="$CHANNEL" \
    -e ITERATIONS="$ITERATIONS" \
    -e SLEEP_MS="$SLEEP_BETWEEN_MS" \
    "$TOOLS" bash -lc 'chmod +x /tmp/_perf_loop.sh && /tmp/_perf_loop.sh'

  # Se traen las muestras al host y se calculan las estadísticas
  docker cp "$TOOLS":/tmp/perf_times_ms.txt "$TIMES_FILE_HOST" >/dev/null
  LC_ALL=C sort -n "$TIMES_FILE_HOST" > "$SORT_FILE_HOST"
  local COUNT MIN MAX SUM AVG P50 P95
  COUNT=$(wc -l < "$SORT_FILE_HOST")
  MIN=$(head -n1 "$SORT_FILE_HOST")
  MAX=$(tail -n1 "$SORT_FILE_HOST")
  SUM=$(awk '{s+=$1} END{print s}' "$SORT_FILE_HOST")
  AVG=$(awk -v s="$SUM" -v n="$COUNT" 'BEGIN{printf("%.2f", s/n)}')
  P50=$(awk -v n="$COUNT" 'NR==int((n+1)/2){print; exit}' "$SORT_FILE_HOST")
  P95=$(awk -v n="$COUNT" 'NR==int(0.95*n+0.5){print; exit}' "$SORT_FILE_HOST")

  echo "commit_latency.count: $COUNT"
  echo "commit_latency.min_ms: $MIN"
  echo "commit_latency.p50_ms: $P50"
  echo "commit_latency.p95_ms: $P95"
  echo "commit_latency.max_ms: $MAX"
  echo "commit_latency.avg_ms: $AVG"
}

raft_stability() {
  log "Estabilidad de Raft durante la prueba"
  # Solo cuenta lo ocurrido desde que empezó la prueba (las elecciones iniciales del
  # arranque de la red no son cambios de líder). Los logs de Fabric salen por stderr.
  local LEADER_CHANGES BLOCKS_WRITTEN
  LEADER_CHANGES=$(for o in "${ORDERERS[@]}"; do docker logs --since "$TEST_START" "$o" 2>&1; done | grep -ci 'became leader' || true)
  BLOCKS_WRITTEN=$(docker logs --since "$TEST_START" orderer1.etsi.com 2>&1 | grep -c 'Writing block' || true)
  echo "raft.leader_changes: $LEADER_CHANGES"
  echo "raft.blocks_written: $BLOCKS_WRITTEN"
}

main() {
  hr; pre_stats; hr
  TEST_START=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  run_latency_loop; hr
  raft_stability; hr
  post_stats; hr
}

main "$@"
