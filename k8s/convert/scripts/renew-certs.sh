#!/usr/bin/env bash
# Reissues every certificate of a converted cluster (same CA), then restarts one set at a time.
set -euo pipefail
. "$(dirname "$0")/env.sh"
umask 077
confirm_context
"$CONVERT_DIR/../scripts/01-generate-certs.sh" --renew
ORG="$(openssl x509 -in "$CERT_DIR/mongodb-0.pem" -noout -subject -nameopt multiline | sed -n 's/^ *organizationName *= //p')"
ca_prompt "$CERT_DIR/ca-private/ca.key"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
RENEW=yes all_certs "$ORG" cfg shard2 mongos
tls_secret
for s in cfg mongodb shard2 mongos; do kc rollout restart "statefulset/$s" >/dev/null; wait_ready "$s"; done
log "Certificates renewed"
