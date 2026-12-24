#!/usr/bin/env bash
# Creates a private CA and one certificate per pod in k8s/certs.
#   ./scripts/01-generate-certs.sh            create what is missing
#   ./scripts/01-generate-certs.sh --renew    reissue pod certificates, same CA
# Asks for a CA passphrase, or reads it from CA_PASSPHRASE.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
umask 077
RENEW=no; [ "${1:-}" = "--renew" ] && RENEW=yes
CERTS="$K8S_DIR/certs"; CA_KEY="$CERTS/ca-private/ca.key"
CERT_ORG="${CERT_ORG:-Example Corp}"
mkdir -p "$CERTS/ca-private"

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
CN = $RS MongoDB CA
[v3_ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
CNF
  openssl genrsa -aes256 -passout env:CA_PASSPHRASE -out "$TMP/ca.key" 4096 2>/dev/null
  openssl req -x509 -new -sha256 -days 3650 -key "$TMP/ca.key" -passin env:CA_PASSPHRASE \
    -config "$TMP/ca.cnf" -out "$TMP/ca.crt" </dev/null || die "Could not create the CA. Run this script again."
  mv "$TMP/ca.crt" "$CERTS/ca.crt"; mv "$TMP/ca.key" "$CA_KEY"
  log "Created CA"
else
  [ -f "$CERTS/ca.crt" ] || die "The CA key exists but certs/ca.crt is missing. Restore it."
  log "Using existing CA"
fi

openssl pkey -in "$CA_KEY" -passin env:CA_PASSPHRASE -noout </dev/null 2>/dev/null || die "Wrong CA passphrase"

for i in 0 1 2; do
  pod="mongodb-$i"; pem="$CERTS/$pod.pem"
  if [ -f "$pem" ] && [ "$RENEW" = no ]; then log "Exists: certs/$pod.pem"; continue; fi
  # Identical O and OU on every member is how MongoDB recognises members
  cat > "$TMP/node.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
[dn]
O = $CERT_ORG
OU = $RS-members
CN = $pod
[v3]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment,keyAgreement
extendedKeyUsage = serverAuth,clientAuth
subjectAltName = DNS:$pod.$DOMAIN,DNS:localhost,IP:127.0.0.1
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
CNF
  openssl genrsa -out "$TMP/node.key" 3072 2>/dev/null
  openssl req -new -sha256 -key "$TMP/node.key" -config "$TMP/node.cnf" -out "$TMP/node.csr"
  # </dev/null: OpenSSL 4 cannot read the passphrase when stdin is a socket
  openssl x509 -req -sha256 -days 825 -in "$TMP/node.csr" -CA "$CERTS/ca.crt" -CAkey "$CA_KEY" \
    -passin env:CA_PASSPHRASE -set_serial "0x$(openssl rand -hex 16)" \
    -extfile "$TMP/node.cnf" -extensions v3 -out "$TMP/node.crt" 2>"$TMP/err" </dev/null \
    || { cat "$TMP/err" >&2; die "Signing failed for $pod"; }
  cat "$TMP/node.crt" "$TMP/node.key" > "$pem.new"
  openssl verify -CAfile "$CERTS/ca.crt" "$pem.new" >/dev/null || die "Verification failed for $pod"
  mv "$pem.new" "$pem"; log "Created certs/$pod.pem"
done
echo "Move certs/ca-private/ to offline storage."
