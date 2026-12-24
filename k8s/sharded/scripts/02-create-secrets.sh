#!/usr/bin/env bash
# Namespace, TLS secret and (once) the database passwords.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
[ -f "$CERT_DIR/ca.crt" ] && [ -f "$CERT_DIR/cfg-0.pem" ] || die "Run 01-generate-certs.sh first"
confirm_context
kubectl get namespace "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"
kubectl label namespace "$NS" --overwrite pod-security.kubernetes.io/enforce=restricted >/dev/null
tls_secret
if kc get secret mongodb-users >/dev/null 2>&1; then
  log "Secret mongodb-users already exists (kept)"
else
  umask 077; f="$(mktemp)"; trap 'rm -f "$f"' EXIT
  { for k in ADMIN MONITOR BACKUP APP; do echo "${k}_PASSWORD=$(openssl rand -hex 24)"; done
    echo "APP_USER=${APP_USER:-app_user}"; echo "APP_DB=${APP_DB:-appdb}"; } > "$f"
  kc create secret generic mongodb-users --from-env-file="$f" >/dev/null
  log "Secret mongodb-users created with new passwords"
fi
