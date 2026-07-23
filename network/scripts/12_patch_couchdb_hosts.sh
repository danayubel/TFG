#!/usr/bin/env bash
# 12_patch_couchdb_hosts.sh
# Si couchdb_* no resuelve en los peers, lo añadimos a /etc/hosts de cada peer.
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ [[ "${VERBOSE:-0}" = "1" ]] && echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }

PEERS=(peer0.buyer.etsi.com peer0.seller.etsi.com peer0.client.etsi.com)
DBS=(couchdb_buyer couchdb_seller couchdb_client)
TIMEOUT=${TIMEOUT:-60}
NET_NAME=docker_fabric_net
NET_ID=$(docker network inspect -f '{{.Id}}' "$NET_NAME")

get_ip(){
  local name="$1" ip=""
  for ((i=1;i<=TIMEOUT;i++)); do
    ip=$(docker inspect -f "{{range .NetworkSettings.Networks}}{{if eq .NetworkID \"$NET_ID\"}}{{.IPAddress}}{{end}}{{end}}" "$name" 2>/dev/null || true)
    [[ -n "$ip" ]] && { echo "$ip"; return 0; }
    sleep 1
  done
  echo ""
}

say "Parcheando couchdb_* en peers si hace falta (timeout ${TIMEOUT}s)"
for db in "${DBS[@]}"; do
  ip=$(get_ip "$db")
  if [[ -z "$ip" ]]; then warn "sin IP para $db en $NET_NAME"; continue; fi
  for peer in "${PEERS[@]}"; do
    if docker exec "$peer" getent hosts "$db" >/dev/null 2>&1; then
      say "$peer ya resuelve $db"
    else
      say "$peer: añado $ip $db a /etc/hosts"
      docker exec "$peer" sh -lc "echo '$ip $db' >> /etc/hosts" || warn "No pude escribir /etc/hosts en $peer"
      docker exec "$peer" getent hosts "$db" >/dev/null 2>&1 || warn "$peer no resuelve $db tras el parche"
    fi
  done
done

ok "Parche couchdb_* listo"