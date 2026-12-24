#!/usr/bin/env bash
# Copies the kit to ~/mongodb-kit on every server. Each server receives only its
# own certificate and only the passwords its role needs. The CA key never leaves.
#   ./scripts/02-push-kit.sh <ssh-user>
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; check_topology
SSH_USER="${1:-}"; [ -n "$SSH_USER" ] || die "Usage: $0 <ssh-user>"

for i in "${!N_HOST[@]}"; do
  host="${N_HOST[$i]}"; ip="${N_IP[$i]}"
  [ -f "$KIT_DIR/certs/$host.pem" ] || die "certs/$host.pem is missing. Run 01-generate-certs.sh first."
  files=(scripts config/cluster.env certs/ca.crt "certs/$host.pem" secrets/monitor.env)
  # First member of each set creates users; the first router creates the cluster
  if [ "$host" = "$(first_of "${N_SET[$i]}")" ] && [ "${N_ROLE[$i]}" != mongos ]; then files+=(secrets/admin.env); fi
  if [ "$host" = "$(first_of mongos)" ]; then files+=(secrets/admin.env secrets/backup.env secrets/app.env); fi
  if [ "$host" = "${BACKUP_HOST:-}" ] && [ "$host" != "$(first_of mongos)" ]; then files+=(secrets/backup.env); fi
  info "Copying to $host ($ip)"
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$KIT_DIR" -cf - "${files[@]}" |
    ssh -p "${SSH_PORT:-22}" "$SSH_USER@$ip" 'umask 077; mkdir -p ~/mongodb-kit && tar -C ~/mongodb-kit -xf -'
  log "$host ready"
done
