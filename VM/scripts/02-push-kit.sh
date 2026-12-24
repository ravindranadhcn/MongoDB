#!/usr/bin/env bash
# Copies this kit to ~/mongodb-kit on each node over SSH. Each node receives only
# its own certificate; the CA private key is never sent.
#   ./scripts/02-push-kit.sh <ssh-user>
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config
SSH_USER="${1:-}"; [ -n "$SSH_USER" ] || die "Usage: $0 <ssh-user>"

for i in 0 1 2; do
  host="${NODE_HOSTS[$i]}"; ip="${NODE_IPS[$i]}"
  [ -f "$KIT_DIR/certs/$host.pem" ] || die "certs/$host.pem is missing. Run 01-generate-certs.sh first."
  info "Copying to $host ($ip)"
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$KIT_DIR" -cf - scripts config/cluster.env certs/ca.crt "certs/$host.pem" |
    ssh -p "${SSH_PORT:-22}" "$SSH_USER@$ip" \
      'umask 077; mkdir -p ~/mongodb-kit && tar -C ~/mongodb-kit -xf -'
  log "$host ready: ~/mongodb-kit"
done
