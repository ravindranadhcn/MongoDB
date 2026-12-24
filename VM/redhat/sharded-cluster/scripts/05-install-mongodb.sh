#!/usr/bin/env bash
# Installs the pinned MongoDB Community version from MongoDB's own repository.
# Run on every node. Also used for patch upgrades (see the runbook).
#   sudo ./scripts/05-install-mongodb.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os

KEY_URL="https://pgp.mongodb.com/server-${MONGO_SERIES%%.*}.asc"
case "$MONGO_SERIES" in [1-8].*) KEY_URL="https://pgp.mongodb.com/server-$MONGO_SERIES.asc" ;; esac

cat > "/etc/yum.repos.d/mongodb-org-$MONGO_SERIES.repo" <<REPO
[mongodb-org-$MONGO_SERIES]
name=MongoDB $MONGO_SERIES
baseurl=https://repo.mongodb.org/yum/redhat/$OS_MAJOR/mongodb-org/$MONGO_SERIES/\$basearch/
gpgcheck=1
enabled=1
gpgkey=$KEY_URL
exclude=mongodb-org*
REPO
info "Installing MongoDB $MONGO_VERSION"
dnf install -y -q --disableexcludes="mongodb-org-$MONGO_SERIES" \
  "mongodb-org-$MONGO_VERSION" "mongodb-org-server-$MONGO_VERSION" "mongodb-org-database-$MONGO_VERSION" \
  "mongodb-org-mongos-$MONGO_VERSION" "mongodb-org-tools-$MONGO_VERSION"

got="$(mongod --version | awk 'NR==1{print $3}')"
[ "$got" = "v$MONGO_VERSION" ] || die "Installed $got, expected v$MONGO_VERSION"
log "Installed mongod $got (held at this version)"
log "Installed mongosh $(mongosh --version)"
