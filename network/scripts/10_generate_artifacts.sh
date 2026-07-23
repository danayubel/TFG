#!/usr/bin/env bash
# 10_generate_artifacts.sh
# Aquí generamos todo lo básico: identidades, genesis y tx del canal.
# No hay misterio, solo que si peta te diga el porqué sin mil líneas.
set -euo pipefail

# Mini helpers para que salga bonito y claro
GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
say(){ echo -e "${BLUE}›${NC} $*"; }
ok(){ echo -e "${GREEN}✓${NC} $*"; }
warn(){ echo -e "${YELLOW}!${NC} $*"; }
fail(){ echo -e "${RED}✗${NC} $*"; exit 1; }
# modo silencioso por defecto; VERBOSE=1 para ver comandos y logs
VERBOSE="${VERBOSE:-0}"
run(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@"; }
rq(){ [[ "$VERBOSE" = "1" ]] && echo -e "${BLUE}\n$ $*${NC}"; "$@" >/dev/null 2>&1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")"/../.. && pwd)"
export FABRIC_CFG_PATH="$ROOT/config"
export PATH="$PATH:$HOME/fabric-samples/bin:$ROOT/bin"
ARTIFACTS_DIR="$ROOT/network/artifacts"
CRYPTO_DIR="$ROOT/config/crypto-config"
CHANNEL_NAME="${CHANNEL_NAME:-marketplace}"
PROFILE_GENESIS="${PROFILE_GENESIS:-MarketplaceGenesis}"
PROFILE_CHANNEL="${PROFILE_CHANNEL:-MarketplaceChannel}"

say "Generando artefactos en $ARTIFACTS_DIR"
[[ -f "$FABRIC_CFG_PATH/crypto-config.yaml" ]] || fail "Falta $FABRIC_CFG_PATH/crypto-config.yaml"
[[ -f "$FABRIC_CFG_PATH/configtx.yaml" ]]      || fail "Falta $FABRIC_CFG_PATH/configtx.yaml"

mkdir -p "$ARTIFACTS_DIR"

say "Identidades (crypto-config)…"
run rm -rf "$CRYPTO_DIR"
rq cryptogen generate --config="$FABRIC_CFG_PATH/crypto-config.yaml" --output="$CRYPTO_DIR"
ok "Identidades listas"

say "Genesis block (perfil $PROFILE_GENESIS)…"
rq configtxgen -profile "$PROFILE_GENESIS" -channelID system-channel -outputBlock "$ARTIFACTS_DIR/genesis.block"
ok "Genesis OK"

say "Tx del canal $CHANNEL_NAME (perfil $PROFILE_CHANNEL)…"
rq configtxgen -profile "$PROFILE_CHANNEL" -outputCreateChannelTx "$ARTIFACTS_DIR/$CHANNEL_NAME.tx" -channelID "$CHANNEL_NAME"
ok "Channel tx OK"

for org in BuyerMSP SellerMSP ClientMSP; do
  out="$ARTIFACTS_DIR/${org}anchors.tx"
  say "Anchor peers de $org…"
  rq configtxgen -profile "$PROFILE_CHANNEL" -outputAnchorPeersUpdate "$out" -channelID "$CHANNEL_NAME" -asOrg "$org"
  ok "Anchors $org OK"
done

ok "Artefactos generados"
if [[ "$VERBOSE" = "1" ]]; then
  ls -1 "$ARTIFACTS_DIR" | sed 's/^/  - /'
fi