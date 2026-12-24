#!/usr/bin/env bash
#   03-deploy.sh          production overlay
#   03-deploy.sh test     small settings for a test cluster
set -euo pipefail
. "$(dirname "$0")/lib.sh"
overlay="${1:-production}"
[ -d "$ROOT_DIR/overlays/$overlay" ] || die "No such overlay: $overlay"
confirm_context; no_sidecar
kc get secret mongodb-tls mongodb-users >/dev/null || die "Run 02-create-secrets.sh first"
kubectl apply -k "$ROOT_DIR/overlays/$overlay"
wait_ready cfg $SHARDS
log "Data servers are running. Routers become ready after 04-init-replica-sets.sh."
