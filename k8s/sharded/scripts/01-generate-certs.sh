#!/usr/bin/env bash
# Private CA and one certificate per pod in sharded/certs.
#   01-generate-certs.sh            create what is missing
#   01-generate-certs.sh --renew    reissue pod certificates, same CA
set -euo pipefail
. "$(dirname "$0")/lib.sh"
umask 077
RENEW=no; [ "${1:-}" = "--renew" ] && RENEW=yes
ORG="${CERT_ORG:-Example Corp}"
mkdir -p "$CERT_DIR/ca-private"; CA_KEY="$CERT_DIR/ca-private/ca.key"
ca_prompt "$CA_KEY"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
if [ ! -f "$CA_KEY" ]; then
  printf '[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n[dn]\nO=%s\nOU=Certificate Authority\nCN=mongodb-sharded CA\n[v3]\nbasicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n' "$ORG" > "$TMP/ca.cnf"
  openssl genrsa -aes256 -passout env:CA_PASSPHRASE -out "$TMP/ca.key" 4096 2>/dev/null
  openssl req -x509 -new -sha256 -days 3650 -key "$TMP/ca.key" -passin env:CA_PASSPHRASE -config "$TMP/ca.cnf" -out "$TMP/ca.crt" </dev/null || die "Could not create the CA"
  mv "$TMP/ca.crt" "$CERT_DIR/ca.crt"; mv "$TMP/ca.key" "$CA_KEY"; log "Created CA"
fi
openssl pkey -in "$CA_KEY" -passin env:CA_PASSPHRASE -noout </dev/null 2>/dev/null || die "Wrong CA passphrase"
all_certs "$ORG" cfg $SHARDS mongos
echo "Move $CERT_DIR/ca-private/ to offline storage."
