#!/usr/bin/env bash
# Creates the namespace, the TLS secret and (once) the database passwords.
#   ./scripts/02-create-secrets.sh
# APP_DB and APP_USER can be set in the environment before the first run.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
C="$K8S_DIR/certs"
for f in ca.crt mongodb-0.pem mongodb-1.pem mongodb-2.pem; do
  [ -f "$C/$f" ] || die "certs/$f is missing. Run 01-generate-certs.sh first."
done
confirm_context

kubectl get namespace "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"
kubectl label namespace "$NS" --overwrite pod-security.kubernetes.io/enforce=restricted >/dev/null

kc create secret generic mongodb-tls --from-file="$C/ca.crt" --from-file="$C/mongodb-0.pem" \
  --from-file="$C/mongodb-1.pem" --from-file="$C/mongodb-2.pem" --dry-run=client -o yaml | kc apply -f - >/dev/null
log "Secret mongodb-tls"

# Never regenerate passwords: the database users would no longer match
if kc get secret mongodb-users >/dev/null 2>&1; then
  log "Secret mongodb-users already exists (kept)"
else
  umask 077; f="$(mktemp)"; trap 'rm -f "$f"' EXIT
  {
    for k in ADMIN MONITOR BACKUP APP; do echo "${k}_PASSWORD=$(openssl rand -hex 24)"; done
    echo "APP_USER=${APP_USER:-app_user}"
    echo "APP_DB=${APP_DB:-appdb}"
  } > "$f"
  kc create secret generic mongodb-users --from-env-file="$f" >/dev/null
  log "Secret mongodb-users created with new passwords"
fi
