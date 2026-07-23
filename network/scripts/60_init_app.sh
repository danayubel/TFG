#!/usr/bin/env bash
# 60_init_app.sh
# Levanta la APP (Node/Express) y verifica que responde contra la red Fabric.
set -euo pipefail

# Salida tipo checklist
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ if [[ "${VERBOSE:-0}" = "1" ]]; then echo -e "${BLUE}›${NC} $*"; fi; return 0; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }
fail(){ echo -e "\033[0;31m✗\033[0m $*"; exit 1; }
VERBOSE="${VERBOSE:-0}"
run(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@"; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
APP_DIR="$ROOT/app"
CCP_FILE="$ROOT/network/artifacts/connection.json"

need(){ command -v "$1" >/dev/null 2>&1 || fail "Falta '$1' en PATH"; }

say "Prerrequisitos app"
need node; need npm
[[ -s "$CCP_FILE" ]] || fail "No existe $CCP_FILE (ejecuta 00/10/20/30/40 antes)"
ok "Node/npm y connection.json OK"

cd "$APP_DIR"

# Dependencias
if [[ ! -d node_modules ]]; then
  say "Instalando dependencias (npm ci)"
  if [[ -f package-lock.json ]]; then
    run npm ci --silent
  else
    run npm install --silent
  fi
  ok "Dependencias instaladas"
else
  ok "Dependencias OK"
fi

# Parar instancia anterior si existe
PID_FILE="$APP_DIR/.app.pid"
if [[ -f "$PID_FILE" ]]; then
  oldpid=$(cat "$PID_FILE" || true)
  if [[ -n "${oldpid:-}" ]] && kill -0 "$oldpid" >/dev/null 2>&1; then
    say "Deteniendo app previa (pid $oldpid)"
    kill "$oldpid" >/dev/null 2>&1 || true
    sleep 1
    kill -9 "$oldpid" >/dev/null 2>&1 || true
  fi
fi

PORT="${PORT:-5173}"
LOG_HTTP="${LOG_HTTP:-0}"
DISCOVERY="${DISCOVERY:-1}"
CHANNEL="${CHANNEL:-marketplace}"
CC_NAME="${CC_NAME:-energy}"
LOG_FILE="${APP_LOG:-/tmp/energy-app.log}"

say "Arrancando app en puerto $PORT (DISCOVERY=$DISCOVERY)"
set +e
nohup env PORT="$PORT" LOG_HTTP="$LOG_HTTP" DISCOVERY="$DISCOVERY" CHANNEL="$CHANNEL" CC_NAME="$CC_NAME" \
  node server.js >"$LOG_FILE" 2>&1 &
app_pid=$!
set -e
echo "$app_pid" > "$PID_FILE"
ok "App lanzada (pid $app_pid)"

# Espera hasta que responda /api/metadata
http_get(){
  local url="$1"
  if command -v curl >/dev/null 2>&1; then
    curl -sS --max-time 2 "$url"
  else
    wget -qO- "$url"
  fi
}

say "Comprobando salud de la app"
tries=30; ok_flag=0
for i in $(seq 1 $tries); do
  body=$(http_get "http://localhost:$PORT/api/metadata" 2>/dev/null || true)
  if [[ -n "${body:-}" && "${body:0:1}" = "{" ]]; then ok_flag=1; break; fi
  sleep 1
  # si el proceso murió, abortamos antes del timeout
  if ! kill -0 "$app_pid" >/dev/null 2>&1; then
    warn "El proceso de la app terminó antes de estar lista"
    break
  fi
done

if [[ $ok_flag -eq 1 ]]; then
  ok "App lista en http://localhost:$PORT"
else
  warn "La app no respondió a /api/metadata en tiempo"
  [[ "$VERBOSE" = "1" ]] && { echo "--- log reciente ---"; tail -n 50 "$LOG_FILE" || true; }
  fail "Inicialización de la app no verificada"
fi

ok "Inicialización completada"
