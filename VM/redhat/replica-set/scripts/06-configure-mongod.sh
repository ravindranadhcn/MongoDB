#!/usr/bin/env bash
# Installs this node's certificate, writes /etc/mongod.conf and starts mongod.
# Run on every node. If mongod is already running, it writes the new files but
# leaves the restart to you, so you can do it one node at a time.
#   sudo ./scripts/06-configure-mongod.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os; detect_node
command -v mongod >/dev/null || die "mongod is not installed. Run 05-install-mongodb.sh first."

# --- Certificates -------------------------------------------------------------
src="$KIT_DIR/certs/$NODE_HOST.pem"; ca="$KIT_DIR/certs/ca.crt"
[ -f "$src" ] && [ -f "$ca" ] || die "certs/$NODE_HOST.pem or certs/ca.crt is missing"
openssl verify -CAfile "$ca" "$src" >/dev/null || die "Certificate is not signed by certs/ca.crt"
openssl x509 -in "$src" -noout -checkend 86400 >/dev/null || die "Certificate has expired or expires within a day"
install -d -m 755 "$TLS_DIR"
install -m 644 "$ca" "$TLS_DIR/ca.crt"
install -m 400 -o "$MONGO_USER" -g "$MONGO_USER" "$src" "$TLS_DIR/server.pem"
log "Certificates installed in $TLS_DIR"

install -d -m 750 -o "$MONGO_USER" -g "$MONGO_USER" "$DB_PATH" "$LOG_DIR"

# --- mongod.conf --------------------------------------------------------------
new="$(mktemp)"; trap 'rm -f "$new"' EXIT
{
cat <<CONF
# Written by 06-configure-mongod.sh for $NODE_HOST. Change cluster.env and re-run.
storage:
  dbPath: $DB_PATH
CONF
[ -n "${OPLOG_MIN_HOURS:-}" ] && echo "  oplogMinRetentionHours: $OPLOG_MIN_HOURS"
[ -n "${WT_CACHE_GB:-}" ] && printf '  wiredTiger:\n    engineConfig:\n      cacheSizeGB: %s\n' "$WT_CACHE_GB"
cat <<CONF

systemLog:
  destination: file
  path: $LOG_DIR/mongod.log
  logAppend: true
  logRotate: reopen

net:
  port: $MONGO_PORT
  bindIp: 127.0.0.1,$NODE_IP
  tls:
    mode: requireTLS
    certificateKeyFile: $TLS_DIR/server.pem
    CAFile: $TLS_DIR/ca.crt
    disabledProtocols: TLS1_0,TLS1_1
    # Applications log in with a password over TLS and need no client certificate
    allowConnectionsWithoutCertificates: true

security:
  authorization: enabled
  # Members prove their identity to each other with their X.509 certificates
  clusterAuthMode: x509
  javascriptEnabled: ${ENABLE_SERVER_JS:-false}

replication:
  replSetName: $REPLSET
CONF
[ -n "${OPLOG_SIZE_MB:-}" ] && echo "  oplogSizeMB: $OPLOG_SIZE_MB"
cat <<'CONF'

operationProfiling:
  mode: off
  slowOpThresholdMs: 100

processManagement:
  timeZoneInfo: /usr/share/zoneinfo
CONF
} > "$new"

if [ -f /etc/mongod.conf ] && ! cmp -s "$new" /etc/mongod.conf; then
  cp -p /etc/mongod.conf "/etc/mongod.conf.$(date +%Y%m%d-%H%M%S).bak"
fi
install -m 644 "$new" /etc/mongod.conf
log "/etc/mongod.conf"

# --- systemd ------------------------------------------------------------------
install -d /etc/systemd/system/mongod.service.d
{
cat <<UNIT
[Unit]
Wants=network-online.target
After=network-online.target mongodb-os-tuning.service
# Never start on an empty directory because the data disk failed to mount
RequiresMountsFor=$DB_PATH
UNIT
[ -n "${DATA_DISK:-}" ] && echo "ConditionPathIsMountPoint=$DB_PATH"
cat <<'UNIT'

[Service]
Restart=on-failure
RestartSec=10
LimitNOFILE=64000
LimitNPROC=64000
TimeoutStopSec=300
UNIT
if [ "$(find /sys/devices/system/node -maxdepth 1 -name 'node[0-9]*' 2>/dev/null | wc -l)" -gt 1 ]; then
  printf 'ExecStart=\nExecStart=/usr/bin/numactl --interleave=all /usr/bin/mongod --config /etc/mongod.conf\n'
fi
} > /etc/systemd/system/mongod.service.d/override.conf
systemctl daemon-reload

# --- Log rotation -------------------------------------------------------------
cat > /etc/logrotate.d/mongod <<CONF
$LOG_DIR/mongod.log {
    daily
    rotate 14
    maxsize 500M
    missingok
    notifempty
    compress
    delaycompress
    create 640 $MONGO_USER $MONGO_USER
    su $MONGO_USER $MONGO_USER
    sharedscripts
    postrotate
        systemctl kill --kill-who=main -s USR1 mongod.service 2>/dev/null || true
    endscript
}
CONF
log "systemd override and log rotation"

# --- Start --------------------------------------------------------------------
if systemctl is-active -q mongod; then
  warn "mongod is already running. Restart it to apply changes: one node at a time, primary last."
  exit 0
fi
systemctl enable -q mongod
systemctl start mongod || { tail -n 20 "$LOG_DIR/mongod.log" >&2 || true; die "mongod did not start. See: journalctl -u mongod"; }
for _ in $(seq 1 30); do
  if mongosh_local --eval 'quit(db.hello().ok ? 0 : 1)' >/dev/null 2>&1; then
    log "mongod is running on $NODE_HOST:$MONGO_PORT"; exit 0
  fi
  sleep 2
done
tail -n 20 "$LOG_DIR/mongod.log" >&2
die "mongod started but does not answer on port $MONGO_PORT"
