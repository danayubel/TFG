#!/usr/bin/env bash
# 20_network_up.sh
# Levanta la red con docker compose. Si algo falta, te lo dice y ya.
set -euo pipefail

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }
fail(){ echo -e "${RED}✗${NC} $*"; exit 1; }
VERBOSE="${VERBOSE:-0}"
run(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@"; }
rq(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@" >/dev/null 2>&1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
ARTIFACTS_DIR="$ROOT/network/artifacts"
COMPOSE_FILE="$ROOT/network/docker/docker-compose.yaml"

[[ -f "$COMPOSE_FILE" ]] || fail "Falta $COMPOSE_FILE"
[[ -f "$ARTIFACTS_DIR/genesis.block" ]] || warn "No veo genesis.block, ¿ejecutaste 10_generate_artifacts.sh?"

say "Levantando contenedores…"
rq docker compose -f "$COMPOSE_FILE" up -d
ok "Contenedores en marcha"

# Parchea /etc/hosts de tools para resoluciones inmediatas
if [[ -f "$ROOT/network/scripts/10_patch_hosts.sh" ]]; then
  if [[ "$VERBOSE" = "1" ]]; then
    bash "$ROOT/network/scripts/10_patch_hosts.sh" || true
  else
    bash "$ROOT/network/scripts/10_patch_hosts.sh" >/dev/null 2>&1 || true
  fi
fi

if [[ "$VERBOSE" = "1" ]]; then
  say "Estado rápido (nombre → estado):"
  if docker compose -f "$COMPOSE_FILE" ps --format '{{.Name}} {{.State}}' >/dev/null 2>&1; then
    docker compose -f "$COMPOSE_FILE" ps --format '{{.Name}} → {{.State}}' | sed 's/^/  - /'
  else
    run docker compose -f "$COMPOSE_FILE" ps
  fi
fi

ok "Red arriba."