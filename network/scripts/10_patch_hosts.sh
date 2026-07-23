#!/usr/bin/env bash
# 10_patch_hosts.sh
# Parche rápido de /etc/hosts en 'tools' para que resuelva nombres al vuelo.
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ [[ "${VERBOSE:-0}" = "1" ]] && echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }

NET_NAME="docker_fabric_net"
TARGET=${TARGET:-tools}
NODES=(orderer1.etsi.com orderer2.etsi.com orderer3.etsi.com peer0.buyer.etsi.com peer0.seller.etsi.com peer0.client.etsi.com)
TIMEOUT=${TIMEOUT:-60}

say "Resolviendo IPs en red $NET_NAME (solo $TARGET)"
NET_ID=$(docker network inspect -f '{{.Id}}' "$NET_NAME")

get_ip(){ docker inspect -f "{{range .NetworkSettings.Networks}}{{if eq .NetworkID \"$NET_ID\"}}{{.IPAddress}}{{end}}{{end}}" "$1" 2>/dev/null || true; }

for node in "${NODES[@]}"; do
  ip=""
  for ((i=1;i<=TIMEOUT;i++)); do ip=$(get_ip "$node"); [[ -n "${ip:-}" ]] && break; sleep 1; done
  if [[ -z "${ip:-}" ]]; then warn "Sin IP para $node"; continue; fi
  say "  - $node -> $ip"
  docker exec "$TARGET" sh -lc "grep -qE '^$ip[[:space:]]+$node(\\$|[[:space:]])' /etc/hosts || echo '$ip $node' >> /etc/hosts" || warn "No pude escribir /etc/hosts en $TARGET"
done

ok "/etc/hosts en $TARGET actualizado"
[[ "${VERBOSE:-0}" = "1" ]] && docker exec "$TARGET" tail -n 20 /etc/hosts || true