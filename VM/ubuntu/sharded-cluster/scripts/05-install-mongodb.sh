#!/usr/bin/env bash
# Installs the pinned MongoDB Community version from MongoDB's own repository.
# Run on every node. Also used for patch upgrades (see the runbook).
#   sudo ./scripts/05-install-mongodb.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os

KEY_URL="https://pgp.mongodb.com/server-${MONGO_SERIES%%.*}.asc"
case "$MONGO_SERIES" in [1-8].*) KEY_URL="https://pgp.mongodb.com/server-$MONGO_SERIES.asc" ;; esac

export DEBIAN_FRONTEND=noninteractive
ring="/usr/share/keyrings/mongodb-server-$MONGO_SERIES.gpg"
curl -fsSL "$KEY_URL" | gpg --batch --yes --dearmor -o "$ring"
chmod 644 "$ring"
echo "deb [ arch=amd64,arm64 signed-by=$ring ] https://repo.mongodb.org/apt/ubuntu $OS_CODENAME/mongodb-org/$MONGO_SERIES multiverse" \
  > "/etc/apt/sources.list.d/mongodb-org-$MONGO_SERIES.list"
apt-get update -qq
server_pkgs=(mongodb-org mongodb-org-database mongodb-org-server mongodb-org-mongos mongodb-org-shell mongodb-org-tools mongodb-org-database-tools-extra)
apt-mark unhold "${server_pkgs[@]}" >/dev/null 2>&1 || true
info "Installing MongoDB $MONGO_VERSION"
apt-get install -y -qq -o Dpkg::Options::=--force-confold "${server_pkgs[@]/%/=$MONGO_VERSION}" >/dev/null
apt-mark hold "${server_pkgs[@]}" >/dev/null

got="$(mongod --version | awk 'NR==1{print $3}')"
[ "$got" = "v$MONGO_VERSION" ] || die "Installed $got, expected v$MONGO_VERSION"
log "Installed mongod $got (held at this version)"
log "Installed mongosh $(mongosh --version)"
