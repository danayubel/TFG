#!/usr/bin/env bash
# ---------------------------------------------
# 00_prereqs.sh
# Comprueba que tienes todo listo para levantar la red y la app.
# Nada raro: docker, compose, binarios de Fabric, configs y Node (para Caliper).
# También te creo el connection.json si no existe para que la API no se queje.
# ---------------------------------------------
set -euo pipefail

# Colores para que se vea algo decente en la terminal
GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'

# Mostrar mensajes informativos solo en VERBOSE para dejar salida limpia por defecto
say()   { if [[ "${VERBOSE:-0}" = "1" ]]; then echo -e "${BLUE}›${NC} $*"; fi; return 0; }
ok()    { echo -e "${GREEN}✓${NC} $*"; }
warn()  { echo -e "${YELLOW}!${NC} $*"; }
fail()  { echo -e "${RED}✗${NC} $*"; exit 1; }
# Muestra el comando y lo ejecuta (y muestra el comando si VERBOSE=1)
VERBOSE="${VERBOSE:-0}"
run()   { [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@"; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
export FABRIC_CFG_PATH="$ROOT/config"
export PATH="$PATH:$ROOT/bin:$HOME/fabric-samples/bin"

say "Proyecto en: $ROOT"
say "FABRIC_CFG_PATH: $FABRIC_CFG_PATH"

need() {
  command -v "$1" >/dev/null 2>&1 || fail "No encuentro el comando '$1' en PATH"
}

# --- Docker y Compose ---
say "Comprobando Docker…"
need docker
# pequeño reintento por si el daemon está arrancando
if ! docker version >/dev/null 2>&1; then
  sleep 1
  docker version >/dev/null 2>&1 || fail "Docker no responde. ¿Está el servicio levantado? (sudo systemctl start docker)"
fi
ok "Docker OK"

say "Comprobando docker compose…"
if docker compose version >/dev/null 2>&1; then
  run bash -lc "docker compose version >/dev/null 2>&1"
  ok "docker compose OK"
else
  if command -v docker-compose >/dev/null 2>&1; then
    run bash -lc "docker-compose version >/dev/null 2>&1"
    ok "docker-compose OK"
  else
    fail "Ni 'docker compose' ni 'docker-compose' disponibles"
  fi
fi

# Grupo docker (para no ir con sudo todo el rato)
if id -nG 2>/dev/null | grep -q '\bdocker\b'; then
  ok "Grupo docker OK"
else
  warn "Tu usuario no está en el grupo 'docker'. Si te pide sudo, añade: sudo usermod -aG docker $USER && newgrp docker"
fi

# --- Binarios de Fabric ---
say "Binarios de Fabric (configtxgen/cryptogen)…"
need configtxgen
need cryptogen
run bash -lc "configtxgen -version >/dev/null 2>&1" || true
run bash -lc "cryptogen version >/dev/null 2>&1" || true
ok "Binarios de Fabric OK"

# --- Ficheros de configuración ---
say "Archivos de config…"
[[ -f "$FABRIC_CFG_PATH/configtx.yaml" ]]      || fail "Falta $FABRIC_CFG_PATH/configtx.yaml"
[[ -f "$FABRIC_CFG_PATH/crypto-config.yaml" ]] || fail "Falta $FABRIC_CFG_PATH/crypto-config.yaml"
ok "Configs presentes (configtx.yaml y crypto-config.yaml)"

# --- Node.js ---
# La app corre en su propio contenedor (node:18), así que Node en el host solo hace falta para Caliper.
say "Node.js en el host (solo para Caliper, 18 o más)…"
SYS_NODE="$(command -v node || true)"
SYS_VER=""; [[ -n "$SYS_NODE" ]] && SYS_VER="$($SYS_NODE -v 2>/dev/null || true)"
[[ "$VERBOSE" = "1" ]] && echo "  Node en el host: ${SYS_NODE:-no encontrado} ${SYS_VER}"
MAJOR=0; [[ -n "$SYS_VER" ]] && MAJOR="$(echo "$SYS_VER" | sed -E 's/^v([0-9]+).*$/\1/')"
if [[ "$MAJOR" -ge 18 ]]; then
  ok "Node $SYS_VER OK"
else
  warn "Node ${SYS_VER:-no instalado} en el host: la app funciona igual, pero Caliper necesita Node 18 o más (p. ej. con nvm)"
fi

# --- Imágenes de Docker (opcional) ---
if [[ "${SKIP_PULL:-0}" != "1" ]]; then
  say "Verificando imágenes de Fabric (silencioso)…"
  images=(
    "hyperledger/fabric-orderer:2.5.7"
    "hyperledger/fabric-peer:2.5.7"
    "hyperledger/fabric-tools:2.5"
  )
  for img in "${images[@]}"; do
    [[ "$VERBOSE" = "1" ]] && printf "  - %s ... " "$img"
    if docker image inspect "$img" >/dev/null 2>&1; then
      [[ "$VERBOSE" = "1" ]] && echo "ya está"
    else
      if docker pull -q "$img" >/dev/null 2>&1; then
        [[ "$VERBOSE" = "1" ]] && echo "descargada"
      else
        [[ "$VERBOSE" = "1" ]] && echo "no encontrada (la traerá compose si hace falta)"
      fi
    fi
  done
  ok "Imágenes listas"
else
  warn "Saltando docker pull (SKIP_PULL=1)"
fi

# --- connection.json para la app ---
ART_DIR="$ROOT/network/artifacts"
mkdir -p "$ART_DIR"
CCP_FILE="$ART_DIR/connection.json"
say "Perfil de conexión para la API: $CCP_FILE"
if [[ ! -s "$CCP_FILE" ]]; then
  say "No existe o está vacío. Lo creo para que la API tenga algo que leer."
  # Ojo: las rutas TLS van relativas desde la carpeta de la API (app/), por eso uso ../config/…
  cat > "$CCP_FILE" << 'JSON'
{
  "name": "marketplace-network",
  "version": "1.0.0",
  "client": {
    "organization": "ClientMSP",
    "connection": { "timeout": { "peer": { "endorser": "300" }, "orderer": "300" } }
  },
  "organizations": {
    "BuyerMSP": { "mspid": "BuyerMSP", "peers": ["peer0.buyer.etsi.com"] },
    "SellerMSP": { "mspid": "SellerMSP", "peers": ["peer0.seller.etsi.com"] },
    "ClientMSP": { "mspid": "ClientMSP", "peers": ["peer0.client.etsi.com"] }
  },
  "orderers": {
    "orderer1.etsi.com": {
      "url": "grpcs://localhost:7050",
      "grpcOptions": {
        "ssl-target-name-override": "orderer1.etsi.com",
        "hostnameOverride": "orderer1.etsi.com",
        "request-timeout": 120001
      },
      "tlsCACerts": { "path": "../config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer1.etsi.com/tls/ca.crt" }
    },
    "orderer2.etsi.com": {
      "url": "grpcs://localhost:8050",
      "grpcOptions": {
        "ssl-target-name-override": "orderer2.etsi.com",
        "hostnameOverride": "orderer2.etsi.com",
        "request-timeout": 120001
      },
      "tlsCACerts": { "path": "../config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer2.etsi.com/tls/ca.crt" }
    },
    "orderer3.etsi.com": {
      "url": "grpcs://localhost:9050",
      "grpcOptions": {
        "ssl-target-name-override": "orderer3.etsi.com",
        "hostnameOverride": "orderer3.etsi.com",
        "request-timeout": 120001
      },
      "tlsCACerts": { "path": "../config/crypto-config/ordererOrganizations/etsi.com/orderers/orderer3.etsi.com/tls/ca.crt" }
    }
  },
  "peers": {
    "peer0.buyer.etsi.com": {
      "url": "grpcs://localhost:7051",
      "grpcOptions": {
        "ssl-target-name-override": "peer0.buyer.etsi.com",
        "hostnameOverride": "peer0.buyer.etsi.com"
      },
      "tlsCACerts": { "path": "../config/crypto-config/peerOrganizations/buyer.etsi.com/peers/peer0.buyer.etsi.com/tls/ca.crt" }
    },
    "peer0.seller.etsi.com": {
      "url": "grpcs://localhost:8051",
      "grpcOptions": {
        "ssl-target-name-override": "peer0.seller.etsi.com",
        "hostnameOverride": "peer0.seller.etsi.com"
      },
      "tlsCACerts": { "path": "../config/crypto-config/peerOrganizations/seller.etsi.com/peers/peer0.seller.etsi.com/tls/ca.crt" }
    },
    "peer0.client.etsi.com": {
      "url": "grpcs://localhost:9051",
      "grpcOptions": {
        "ssl-target-name-override": "peer0.client.etsi.com",
        "hostnameOverride": "peer0.client.etsi.com"
      },
      "tlsCACerts": { "path": "../config/crypto-config/peerOrganizations/client.etsi.com/peers/peer0.client.etsi.com/tls/ca.crt" }
    }
  },
  "channels": {
    "marketplace": {
      "orderers": ["orderer1.etsi.com", "orderer2.etsi.com", "orderer3.etsi.com"],
      "peers": {
        "peer0.buyer.etsi.com": { "endorsingPeer": true, "chaincodeQuery": true, "ledgerQuery": true, "eventSource": true },
        "peer0.seller.etsi.com": { "endorsingPeer": true, "chaincodeQuery": true, "ledgerQuery": true, "eventSource": true },
        "peer0.client.etsi.com": { "endorsingPeer": true, "chaincodeQuery": true, "ledgerQuery": true, "eventSource": true }
      }
    }
  }
}
JSON
  # Comprobación tonta de que no se ha quedado en blanco
  grep -q '"channels"' "$CCP_FILE" || fail "Algo ha ido mal escribiendo $CCP_FILE"
  ok "connection.json generado"
else
  ok "connection.json ya existía (todo bien)"
fi

ok "Prerrequisitos listos. A por el siguiente script."
