#!/usr/bin/env bash
# Installs the operations scripts in /opt/mongodb-ops and schedules them.
#   sudo ./scripts/08-install-ops.sh                 health check every 5 minutes
#   sudo ./scripts/08-install-ops.sh --with-backup   also a nightly backup (ONE node only)
# Needs /etc/mongodb-ops/monitor.env, and backup.env for --with-backup.
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root "$@"; detect_os; detect_node
BACKUP=no; [ "${1:-}" = "--with-backup" ] && BACKUP=yes
[ -r "$OPS_DIR/monitor.env" ] || die "Copy $OPS_DIR/monitor.env from node 1 first"
if [ "$BACKUP" = yes ] && [ ! -r "$OPS_DIR/backup.env" ]; then die "Copy $OPS_DIR/backup.env from node 1 first"; fi

install -d -m 700 "$OPS_DIR"
chown root:root "$OPS_DIR"/*.env; chmod 600 "$OPS_DIR"/*.env
install -d -m 755 /opt/mongodb-ops /opt/mongodb-ops/lib /opt/mongodb-ops/ops
install -m 644 "$KIT_DIR/scripts/lib/common.sh" /opt/mongodb-ops/lib/
install -m 755 "$KIT_DIR"/scripts/ops/*.sh /opt/mongodb-ops/ops/
install -m 600 "$KIT_DIR/config/cluster.env" "$OPS_DIR/cluster.env"

unit() { # name description schedule
  cat > "/etc/systemd/system/mongodb-$1.service" <<UNIT
[Unit]
Description=$2
After=mongod.service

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
if [ "$BACKUP" = yes ]; then
  unit backup "MongoDB logical backup" $'OnCalendar=*-*-* 02:00:00\nRandomizedDelaySec=300'
  install -d -m 700 "$BACKUP_DIR"
fi
systemctl daemon-reload
systemctl enable -q --now mongodb-health-check.timer
log "Health check scheduled: journalctl -u mongodb-health-check"
if [ "$BACKUP" = yes ]; then
  systemctl enable -q --now mongodb-backup.timer
  log "Backup scheduled daily at 02:00 into $BACKUP_DIR"
fi
if [ ! -x "$OPS_DIR/alert.sh" ]; then
  warn "No alerting yet: failures only reach the journal. See 'Alerting' in the guide."
fi
