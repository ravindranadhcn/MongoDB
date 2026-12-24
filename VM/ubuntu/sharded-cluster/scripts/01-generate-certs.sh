#!/usr/bin/env bash
# Creates a private CA, one TLS certificate per server in ./certs and the database
# passwords in ./secrets.
# Run ONCE on a trusted admin machine (Linux or macOS), not on the DB nodes.
#   ./scripts/01-generate-certs.sh            create what is missing
#   ./scripts/01-generate-certs.sh --renew    reissue node certs with the same CA
# Prompts for a CA passphrase, or reads it from the CA_PASSPHRASE variable.
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; check_topology
umask 077

RENEW=no; [ "${1:-}" = "--renew" ] && RENEW=yes
CERTS="$KIT_DIR/certs"
CA_KEY="$CERTS/ca-private/ca.key"
mkdir -p "$CERTS/ca-private"
command -v openssl >/dev/null || die "openssl is not installed"

if [ -z "${CA_PASSPHRASE:-}" ]; then
  read -rsp "CA key passphrase (12+ characters): " CA_PASSPHRASE; echo
  if [ ! -f "$CA_KEY" ]; then
    read -rsp "Repeat passphrase: " again; echo
    [ "$CA_PASSPHRASE" = "$again" ] || die "Passphrases do not match"
  fi
fi
[ "${#CA_PASSPHRASE}" -ge 12 ] || die "Passphrase must have at least 12 characters"
export CA_PASSPHRASE

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

if [ ! -f "$CA_KEY" ]; then
  cat > "$TMP/ca.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = v3_ca
prompt = no
[dn]
O = $CERT_ORG
OU = Certificate Authority
CN = $CLUSTER_NAME MongoDB CA
[v3_ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
CNF
  # Build and check the CA in a temporary directory, so that a failure can never
  # leave a half-made CA behind
  openssl genrsa -aes256 -passout env:CA_PASSPHRASE -out "$TMP/ca.key" 4096 2>/dev/null
  openssl req -x509 -new -sha256 -days "${CA_DAYS:-3650}" -key "$TMP/ca.key" \
    -passin env:CA_PASSPHRASE -config "$TMP/ca.cnf" -out "$TMP/ca.crt" </dev/null ||
    die "Could not create the CA. Nothing was saved; run this script again."
  openssl verify -CAfile "$TMP/ca.crt" "$TMP/ca.crt" >/dev/null || die "The new CA failed verification"
  mv "$TMP/ca.crt" "$CERTS/ca.crt"
  mv "$TMP/ca.key" "$CA_KEY"
  log "Created CA: certs/ca.crt"
else
  [ -f "$CERTS/ca.crt" ] || die "certs/ca-private/ca.key exists but certs/ca.crt is missing. Restore it from your copy."
  log "Using existing CA: certs/ca.crt"
fi

openssl pkey -in "$CA_KEY" -passin env:CA_PASSPHRASE -noout </dev/null 2>/dev/null || die "Wrong CA passphrase"

for i in "${!N_HOST[@]}"; do
  host="${N_HOST[$i]}"; ip="${N_IP[$i]}"; pem="$CERTS/$host.pem"
  if [ -f "$pem" ] && [ "$RENEW" = no ]; then log "Exists: certs/$host.pem"; continue; fi
  # O and OU must be identical on every server (mongod and mongos): that is how
  # MongoDB recognises cluster members. Never issue application certificates with this same O + OU.
  cat > "$TMP/node.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
[dn]
O = $CERT_ORG
OU = $CLUSTER_NAME-members
CN = $host
[v3]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment,keyAgreement
extendedKeyUsage = serverAuth,clientAuth
subjectAltName = DNS:$host,DNS:localhost,IP:$ip,IP:127.0.0.1
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
CNF
  openssl genrsa -out "$TMP/node.key" 3072 2>/dev/null
  openssl req -new -sha256 -key "$TMP/node.key" -config "$TMP/node.cnf" -out "$TMP/node.csr"
  # </dev/null: OpenSSL 4 cannot read the passphrase when stdin is a socket
  openssl x509 -req -sha256 -days "${CERT_DAYS:-825}" -in "$TMP/node.csr" \
    -CA "$CERTS/ca.crt" -CAkey "$CA_KEY" -passin env:CA_PASSPHRASE \
    -set_serial "0x$(openssl rand -hex 16)" \
    -extfile "$TMP/node.cnf" -extensions v3 -out "$TMP/node.crt" 2>"$TMP/err" </dev/null \
    || { cat "$TMP/err" >&2; die "Signing failed for $host"; }
  cat "$TMP/node.crt" "$TMP/node.key" > "$pem.new"
  openssl verify -CAfile "$CERTS/ca.crt" "$pem.new" >/dev/null || die "Verification failed for $host"
  mv "$pem.new" "$pem"
  log "Created certs/$host.pem"
done

# Passwords are generated once and never overwritten: the database users must match
SECRETS="$KIT_DIR/secrets"; mkdir -p "$SECRETS"
for pair in admin:admin monitor:monitor backup:backup "app:$APP_USER"; do
  f="$SECRETS/${pair%%:*}.env"
  [ -f "$f" ] || printf "MDB_USER='%s'\nMDB_PASSWORD='%s'\n" "${pair#*:}" "$(openssl rand -hex 24)" > "$f"
done
log "Passwords in secrets/ (store them in your vault)"

echo
warn "Move certs/ca-private/ to offline storage. It is never needed on a database node."
