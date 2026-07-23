#!/usr/bin/env bash
# Simple Fabric perf runner for your network
# Outputs: commit latency stats, Raft stability markers, and resource usage snapshot (pre/post)
set -euo pipefail

# Config
ORDERERS=(orderer1.etsi.com orderer2.etsi.com orderer3.etsi.com)
PEERS=(peer0.buyer.etsi.com peer0.seller.etsi.com peer0.client.etsi.com)
CHANNEL=marketplace
TOOLS=tools
ROOT_IN_TOOLS=/workspace
ITERATIONS=${ITERATIONS:-30}
SLEEP_BETWEEN_MS=${SLEEP_BETWEEN_MS:-200}
WINDOW_MINS=${WINDOW_MINS:-20}
OUT_HOST_DIR=${OUT_HOST_DIR:-/tmp}
TIMES_FILE_HOST="$OUT_HOST_DIR/perf_times_ms.txt"
SORT_FILE_HOST="$OUT_HOST_DIR/perf_times_sorted_ms.txt"

log() { echo "[perf] $*"; }
hr() { printf '%*s\n' 60 '' | tr ' ' '-'; }

pre_stats() {
  log "Pre-test resource snapshot"
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' "${ORDERERS[@]}" "${PEERS[@]}"
}

post_stats() {
  log "Post-test resource snapshot"
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' "${ORDERERS[@]}" "${PEERS[@]}"
}

run_latency_loop() {
  log "Running $ITERATIONS invokes (RegisterAccount) with --waitForEvent"
  # Copy and run inner script inside tools to avoid complex quoting issues
  docker cp "${BASH_SOURCE[0]%/*}/perf_inner_loop.sh" "$TOOLS":/tmp/_perf_loop.sh
  docker exec \
    -e ROOT="$ROOT_IN_TOOLS" \
    -e CHANNEL="$CHANNEL" \
    -e ITERATIONS="$ITERATIONS" \
    -e SLEEP_MS="$SLEEP_BETWEEN_MS" \
    "$TOOLS" bash -lc 'chmod +x /tmp/_perf_loop.sh && /tmp/_perf_loop.sh'

  # bring samples to host and compute stats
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
  log "Checking Raft stability (last ${WINDOW_MINS}m)"
  local SINCE="${WINDOW_MINS}m"
  local LEADER_CHANGES
  LEADER_CHANGES=$( (docker logs --since "$SINCE" "${ORDERERS[@]}" 2>/dev/null | egrep -i 'became leader|elected' || true) | wc -l | xargs)
  local BLOCKS_WRITTEN
  BLOCKS_WRITTEN=$(docker logs --since "$SINCE" orderer1.etsi.com 2>/dev/null | egrep -c 'writeBlock -> Writing block' || true)
  echo "raft.leader_changes_last_${WINDOW_MINS}m: $LEADER_CHANGES"
  echo "raft.blocks_written_last_${WINDOW_MINS}m: $BLOCKS_WRITTEN"
}

main() {
  hr; pre_stats; hr
  run_latency_loop; hr
  raft_stability; hr
  post_stats; hr
}

main "$@"
