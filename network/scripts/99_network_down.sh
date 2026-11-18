#!/usr/bin/env bash
set -euo pipefail

# Helpers de salida breve
green='\033[0;32m'; blue='\033[0;34m'; yellow='\033[1;33m'; nc='\033[0m'
say(){ echo -e "${blue}›${nc} $*"; }
ok(){ echo -e "${green}✓${nc} $*"; }
warn(){ echo -e "${yellow}!${nc} $*"; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
COMPOSE_DIR="$ROOT/network/docker"

say "Bajando red y limpiando"
pushd "$COMPOSE_DIR" >/dev/null
if docker compose -f docker-compose.yaml --profile app --profile couchdb down -v --remove-orphans >/dev/null 2>&1; then
  ok "Contenedores abajo"
else
  warn "Algún contenedor ya estaba caído"
fi
popd >/dev/null

rm -rf "$ROOT/config/crypto-config" "$ROOT/network/artifacts" || true
ok "Artefactos eliminados"

ok "Listo"