#!/usr/bin/env bash
# Adds config servers, routers and shard2 beside the running replica set.
# The replica set is not restarted. Restore certs/ca-private/ca.key first.
set -euo pipefail
. "$(dirname "$0")/env.sh"
umask 077
[ -f "$CERT_DIR/ca.crt" ] && [ -f "$CERT_DIR/ca-private/ca.key" ] || die "certs/ca.crt and certs/ca-private/ca.key are needed"
confirm_context
no_sidecar
! is_converted || die "rs-prod is already a shard: running this again would undo that. To renew certificates use renew-certs.sh."
kc rollout status statefulset/mongodb --timeout=60s >/dev/null || die "The replica set is not healthy. Fix that first."
ORG="$(openssl x509 -in "$CERT_DIR/mongodb-0.pem" -noout -subject -nameopt multiline | sed -n 's/^ *organizationName *= //p')"
[ -n "$ORG" ] || die "Cannot read the organisation from certs/mongodb-0.pem"
ca_prompt "$CERT_DIR/ca-private/ca.key"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
all_certs "$ORG" cfg shard2 mongos
tls_secret
kubectl apply -k "$CONVERT_DIR/stage1-new-servers"
wait_ready cfg shard2
init_set cfg
init_set shard2
wait_ready mongos
cluster_users
log "New servers are ready. Production is unchanged. Next: 02-convert-replica-set.sh"
