#!/usr/bin/env bash
# Writes the configuration for this server's role (config, shard or mongos) and
# starts it. Safe to re-run; if the service is running, restart it yourself, one
# server at a time.
#   sudo ./scripts/06-configure-node.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; check_topology; require_root; detect_os; detect_node
command -v mongod >/dev/null && command -v mongos >/dev/null || die "Run 05-install-mongodb.sh first"

src="$KIT_DIR/certs/$NODE_HOST.pem"; ca="$KIT_DIR/certs/ca.crt"
[ -f "$src" ] && [ -f "$ca" ] || die "certs/$NODE_HOST.pem or certs/ca.crt is missing"
openssl verify -CAfile "$ca" "$src" >/dev/null || die "Certificate is not signed by certs/ca.crt"
openssl x509 -in "$src" -noout -checkend 86400 >/dev/null || die "Certificate expires within a day"
install -d -m 755 "$TLS_DIR"
install -m 644 "$ca" "$TLS_DIR/ca.crt"
install -m 400 -o "$MONGO_USER" -g "$MONGO_USER" "$src" "$TLS_DIR/server.pem"
install -d -m 750 -o "$MONGO_USER" -g "$MONGO_USER" "$LOG_DIR"
log "Certificates installed"

net_block() {
  cat <<CONF
net:
  port: $PORT
  bindIp: 127.0.0.1,$NODE_IP
  tls:
    mode: requireTLS
    certificateKeyFile: $TLS_DIR/server.pem
    CAFile: $TLS_DIR/ca.crt
    disabledProtocols: TLS1_0,TLS1_1
    allowConnectionsWithoutCertificates: true
CONF
}

new="$(mktemp)"; trap 'rm -f "$new"' EXIT
if [ "$ROLE" = mongos ]; then
  conf=/etc/mongos.conf
  {
    echo "# Written by 06-configure-node.sh for $NODE_HOST"
    printf 'systemLog:\n  destination: file\n  path: %s/mongos.log\n  logAppend: true\n  logRotate: reopen\n\n' "$LOG_DIR"
    net_block
    cat <<CONF

security:
  clusterAuthMode: x509
  javascriptEnabled: ${ENABLE_SERVER_JS:-false}

sharding:
  configDB: $CONFIG_SET/$(set_hosts "$CONFIG_SET")
CONF
  } > "$new"
else
  conf=/etc/mongod.conf
  install -d -m 750 -o "$MONGO_USER" -g "$MONGO_USER" "$DB_PATH"
  clusterRole=shardsvr; [ "$ROLE" = config ] && clusterRole=configsvr
  {
    echo "# Written by 06-configure-node.sh for $NODE_HOST"
    printf 'storage:\n  dbPath: %s\n' "$DB_PATH"
    [ -n "${OPLOG_MIN_HOURS:-}" ] && echo "  oplogMinRetentionHours: $OPLOG_MIN_HOURS"
    printf '\nsystemLog:\n  destination: file\n  path: %s/mongod.log\n  logAppend: true\n  logRotate: reopen\n\n' "$LOG_DIR"
    net_block
    cat <<CONF

security:
  authorization: enabled
  clusterAuthMode: x509
  javascriptEnabled: ${ENABLE_SERVER_JS:-false}

replication:
  replSetName: $SET

sharding:
  clusterRole: $clusterRole

operationProfiling:
  mode: off
  slowOpThresholdMs: 100

processManagement:
  timeZoneInfo: /usr/share/zoneinfo
CONF
  } > "$new"
fi
if [ -f "$conf" ] && ! cmp -s "$new" "$conf"; then cp -p "$conf" "$conf.$(date +%Y%m%d-%H%M%S).bak"; fi
install -m 644 "$new" "$conf"
log "$conf"

numa=""
if [ "$(find /sys/devices/system/node -maxdepth 1 -name 'node[0-9]*' 2>/dev/null | wc -l)" -gt 1 ]; then
  numa="/usr/bin/numactl --interleave=all "
fi
if [ "$ROLE" = mongos ]; then
  systemctl disable -q --now mongod 2>/dev/null || true   # a router stores no data
  cat > /etc/systemd/system/mongos.service <<UNIT
[Unit]
Description=MongoDB query router
Wants=network-online.target
After=network-online.target mongodb-os-tuning.service

[Service]
User=$MONGO_USER
Group=$MONGO_USER
ExecStart=${numa}/usr/bin/mongos --config /etc/mongos.conf
Restart=on-failure
RestartSec=10
LimitNOFILE=64000
LimitNPROC=64000
TimeoutStopSec=60

[Install]
WantedBy=multi-user.target
UNIT
else
  install -d /etc/systemd/system/mongod.service.d
  {
    printf '[Unit]\nWants=network-online.target\nAfter=network-online.target mongodb-os-tuning.service\n'
    printf 'RequiresMountsFor=%s\n' "$DB_PATH"
    [ -n "${DATA_DISK:-}" ] && echo "ConditionPathIsMountPoint=$DB_PATH"
    printf '\n[Service]\nRestart=on-failure\nRestartSec=10\nLimitNOFILE=64000\nLimitNPROC=64000\nTimeoutStopSec=300\n'
    if [ -n "$numa" ]; then printf 'ExecStart=\nExecStart=%s/usr/bin/mongod --config /etc/mongod.conf\n' "$numa"; fi
  } > /etc/systemd/system/mongod.service.d/override.conf
fi
systemctl daemon-reload

cat > /etc/logrotate.d/mongodb-kit <<CONF
$LOG_DIR/$SERVICE.log {
    daily
    rotate 14
    maxsize 500M
    missingok
    notifempty
    compress
    delaycompress
    create 640 $MONGO_USER $MONGO_USER
    su $MONGO_USER $MONGO_USER
    postrotate
        systemctl kill --kill-who=main -s USR1 $SERVICE.service 2>/dev/null || true
    endscript
}
CONF
rm -f /etc/logrotate.d/mongod
log "systemd unit and log rotation"

if systemctl is-active -q "$SERVICE"; then
  warn "$SERVICE is already running. Restart it to apply changes: one server at a time, primaries last."
  exit 0
fi
systemctl enable -q "$SERVICE"
systemctl start "$SERVICE" || die "$SERVICE did not start. See: journalctl -u $SERVICE and $LOG_DIR/$SERVICE.log"
# A router answers only after the config replica set has been initiated
for _ in $(seq 1 30); do
  if mongosh_local --eval 'quit(db.hello().ok ? 0 : 1)' >/dev/null 2>&1; then
    log "$SERVICE is running on $NODE_HOST:$PORT"; exit 0
  fi
  sleep 2
done
die "$SERVICE started but does not answer on port $PORT. See $LOG_DIR/$SERVICE.log"
