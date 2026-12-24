#!/bin/bash
# Run by the backup CronJob: full logical backup from a secondary, with oplog.
set -euo pipefail
umask 077
out="/backup/rs-prod-$(date -u +%Y%m%dT%H%M%SZ).archive.gz"
trap 'rm -f /tmp/dump.yaml "$out.partial"' EXIT
# The config file keeps the password out of the process list
echo "uri: \"mongodb://backup:$BACKUP_PASSWORD@$SEEDS/?replicaSet=rs-prod&authSource=admin&tls=true&tlsCAFile=/etc/mongodb/tls/ca.crt&readPreference=secondary\"" > /tmp/dump.yaml
mongodump --config=/tmp/dump.yaml --oplog --gzip --archive="$out.partial"
gzip -t "$out.partial"
mv "$out.partial" "$out"
(cd /backup && sha256sum "$(basename "$out")" > "$out.sha256")
echo "Created $out"
# Old backups are removed only after a new one has succeeded
find /backup -maxdepth 1 -name 'rs-prod-*.archive.gz*' -mtime "+${RETENTION_DAYS:-7}" -delete
