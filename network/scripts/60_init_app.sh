#!/usr/bin/env bash
# 60_init_app.sh
# Levanta el contenedor "app" (API REST + interfaz web) y comprueba que responde contra la red.
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ if [[ "${VERBOSE:-0}" = "1" ]]; then echo -e "${BLUE}›${NC} $*"; fi; return 0; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }
fail(){ echo -e "\033[0;31m✗\033[0m $*"; exit 1; }
VERBOSE="${VERBOSE:-0}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
COMPOSE_FILE="$ROOT/network/docker/docker-compose.yaml"
CCP_FILE="$ROOT/network/artifacts/connection.json"

command -v docker >/dev/null 2>&1 || fail "Falta 'docker' en PATH"
[[ -s "$CCP_FILE" ]] || fail "No existe $CCP_FILE (ejecuta 00/10/20/30/40 antes)"
ok "Docker y connection.json OK"

# Por si quedó una instancia antigua lanzada fuera de Docker
PID_FILE="$ROOT/app/.app.pid"
if [[ -f "$PID_FILE" ]]; then
  oldpid=$(cat "$PID_FILE" || true)
  if [[ -n "${oldpid:-}" ]] && kill -0 "$oldpid" >/dev/null 2>&1; then
    say "Deteniendo instancia anterior (pid $oldpid)"
    kill "$oldpid" >/dev/null 2>&1 || true
  fi
  rm -f "$PID_FILE"
fi

export PORT="${PORT:-5173}"
export DISCOVERY="${DISCOVERY:-0}"
export LOG_HTTP="${LOG_HTTP:-0}"
export CHANNEL="${CHANNEL:-marketplace}"
export CC_NAME="${CC_NAME:-energy}"

say "Arrancando contenedor app en el puerto $PORT (DISCOVERY=$DISCOVERY)"
# Se recrea para que coja los cambios de server.js; el contenedor instala las dependencias si faltan
docker compose -f "$COMPOSE_FILE" --profile app up -d --force-recreate app >/dev/null 2>&1 \
  || fail "No se pudo arrancar el contenedor app"
ok "Contenedor app lanzado"

http_get(){ curl -sS --max-time 2 "$1"; }

say "Comprobando que la app responde"
ok_flag=0
for i in $(seq 1 90); do
  body=$(http_get "http://localhost:$PORT/api/metadata" 2>/dev/null || true)
  if [[ -n "${body:-}" && "${body:0:1}" = "{" ]]; then ok_flag=1; break; fi
  sleep 1
  if [[ "$(docker inspect -f '{{.State.Running}}' app 2>/dev/null || echo false)" != "true" ]]; then
    warn "El contenedor app se ha parado antes de estar listo"
    break
  fi
done

if [[ $ok_flag -eq 1 ]]; then
  ok "App lista en http://localhost:$PORT"
else
  warn "La app no respondió a /api/metadata a tiempo"
  [[ "$VERBOSE" = "1" ]] && docker logs --tail 50 app || true
  fail "No se ha podido verificar la app (docker logs app)"
fi

ok "Inicialización completada"
