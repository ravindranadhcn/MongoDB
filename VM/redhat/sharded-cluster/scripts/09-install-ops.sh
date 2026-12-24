#!/usr/bin/env bash
# Run on every server after 08. Stores this server's passwords in
# /etc/mongodb-ops, removes them from the kit folder, installs the tools and
# schedules health checks (and the backup on BACKUP_HOST).
#   sudo ./scripts/09-install-ops.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os; detect_node

install -d -m 700 "$OPS_DIR"
for f in "$KIT_DIR"/secrets/*.env; do
  [ -f "$f" ] || continue
  install -m 600 "$f" "$OPS_DIR/$(basename "$f")"; rm -f "$f"
done
[ -r "$OPS_DIR/monitor.env" ] || die "Missing $OPS_DIR/monitor.env"
install -d -m 755 /opt/mongodb-ops /opt/mongodb-ops/lib /opt/mongodb-ops/ops
install -m 644 "$KIT_DIR/scripts/lib/common.sh" /opt/mongodb-ops/lib/
install -m 755 "$KIT_DIR"/scripts/ops/*.sh /opt/mongodb-ops/ops/
install -m 600 "$KIT_DIR/config/cluster.env" "$OPS_DIR/cluster.env"

unit() { # name description schedule
  cat > "/etc/systemd/system/mongodb-$1.service" <<UNIT
[Unit]
Description=$2

[Service]
Type=oneshot
Environment=HOME=/root
ExecStart=/opt/mongodb-ops/ops/$1.sh
UNIT
  cat > "/etc/systemd/system/mongodb-$1.timer" <<UNIT
[Unit]
Description=Schedule: $2

[Timer]
$3
Persistent=true

[Install]
WantedBy=timers.target
UNIT
}
unit health-check "MongoDB health check" $'OnCalendar=*:0/5\nRandomizedDelaySec=20'
systemctl daemon-reload
systemctl enable -q --now mongodb-health-check.timer
log "Health check every 5 minutes"

if [ "$NODE_HOST" = "${BACKUP_HOST:-}" ]; then
  [ "$ROLE" = mongos ] || die "BACKUP_HOST must be one of the mongos routers"
  case "${BACKUP_MODE:-}" in
    locked|online)
      [ -r "$OPS_DIR/backup.env" ] || die "Missing $OPS_DIR/backup.env"
      unit backup "MongoDB cluster backup ($BACKUP_MODE)" $'OnCalendar=*-*-* 02:00:00'
      install -d -m 700 "$BACKUP_DIR"
      systemctl daemon-reload; systemctl enable -q --now mongodb-backup.timer
      log "Backup daily at 02:00, mode $BACKUP_MODE" ;;
    *) warn "BACKUP_MODE is not set: NO BACKUP is scheduled. Read the comments in cluster.env." ;;
  esac
fi
[ -x "$OPS_DIR/alert.sh" ] || warn "No $OPS_DIR/alert.sh: failures only reach the journal"
