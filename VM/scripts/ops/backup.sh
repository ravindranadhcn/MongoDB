#!/usr/bin/env bash
# Full logical backup, read from a secondary, consistent to a point in time (--oplog).
# Runs nightly from mongodb-backup.timer on the backup node.
# If /etc/mongodb-ops/post-backup.sh exists it is called with the archive path:
# use it to copy the backup OFF this server.
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root; load_creds backup
umask 077
mkdir -p "$BACKUP_DIR"
exec 9>"$BACKUP_DIR/.lock"; flock -n 9 || die "Another backup is running"

fail() {
  [ -x "$OPS_DIR/alert.sh" ] && "$OPS_DIR/alert.sh" CRITICAL "$(hostname): MongoDB backup FAILED"
  die "Backup failed"
}
out="$BACKUP_DIR/$REPLSET-$(date -u +%Y%m%dT%H%M%SZ).archive.gz"
conf="$(mktemp)"; trap 'rm -f "$conf" "$out.partial"' EXIT
# The config file keeps the password out of the process list
echo "uri: \"mongodb://$MDB_USER:$MDB_PASSWORD@$SEEDS/?replicaSet=$REPLSET&authSource=admin&tls=true&tlsCAFile=$TLS_DIR/ca.crt&readPreference=secondary\"" > "$conf"

info "Backing up $REPLSET"
mongodump --config="$conf" --oplog --gzip --archive="$out.partial" || fail
gzip -t "$out.partial" || fail
mv "$out.partial" "$out"
(cd "$BACKUP_DIR" && sha256sum "$(basename "$out")" > "$out.sha256")
log "Created $out ($(du -h "$out" | cut -f1))"

if [ -x "$OPS_DIR/post-backup.sh" ]; then
  "$OPS_DIR/post-backup.sh" "$out" || fail
  log "post-backup.sh finished"
else
  warn "The backup exists only on this server. Add $OPS_DIR/post-backup.sh to copy it elsewhere."
fi
# Old backups are removed only after a new one has succeeded
find "$BACKUP_DIR" -maxdepth 1 -name "$REPLSET-*.archive.gz*" -mtime "+${BACKUP_RETENTION_DAYS:-7}" -delete
