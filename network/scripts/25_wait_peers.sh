#!/usr/bin/env bash
# 25_wait_peers.sh
# Espera exprés: comprobamos que los contenedores de peers estén "Running" y seguimos.
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ if [[ "${VERBOSE:-0}" = "1" ]]; then echo -e "${BLUE}›${NC} $*"; fi; return 0; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }
VERBOSE="${VERBOSE:-0}"
run(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@"; }

[[ "${SKIP_WAIT:-0}" == "1" ]] && { warn "SKIP_WAIT=1 → me lo salto"; exit 0; }

peers=( peer0.buyer.etsi.com peer0.seller.etsi.com peer0.client.etsi.com )
TIMEOUT_SECONDS=${TIMEOUT_SECONDS:-8}
interval=2
retries=$(( (TIMEOUT_SECONDS + interval - 1) / interval ))

say "Chequeando peers (estado Running) ~${TIMEOUT_SECONDS}s…"

is_running(){
  local name="$1"
  # si no existe o no está corriendo, devolvemos 1 sin romper set -e
  if ! docker inspect -f '{{.State.Running}}' "$name" >/dev/null 2>&1; then
    return 1
  fi
  [[ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null || echo false)" == "true" ]]
}

for ((i=1; i<=retries; i++)); do
  ready=0
  for p in "${peers[@]}"; do
    is_running "$p" && ((ready++)) || true
  done
  if [[ $ready -eq ${#peers[@]} ]]; then
    ok "Peers listos (${ready}/${#peers[@]})."
    exit 0
  fi
  sleep "$interval"
done

warn "Algunos peers aún no reportan Running (${ready}/${#peers[@]}). Continuo."
exit 0