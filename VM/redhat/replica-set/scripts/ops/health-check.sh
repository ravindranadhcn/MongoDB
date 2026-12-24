#!/usr/bin/env bash
# Checks this node and the replica set. Exit code: 0 ok, 1 warning, 2 critical.
# Runs every 5 minutes from mongodb-health-check.timer. When something is wrong
# it calls /etc/mongodb-ops/alert.sh "<severity>" "<message>" if that exists.
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root; detect_os; detect_node; load_creds monitor

LAG_WARN=10; LAG_CRIT=60          # seconds behind the primary
OPLOG_WARN=24                     # hours of oplog
DISK_WARN=75; DISK_CRIT=90        # percent used
CERT_WARN=30; CERT_CRIT=7         # days until expiry
BACKUP_MAX_AGE=26                 # hours

RC=0; PROBLEMS=()
report() { # severity message
  case "$1" in
    0) log "$2" ;;
    1) warn "$2"; PROBLEMS+=("$2"); [ "$RC" -lt 1 ] && RC=1 ;;
    2) printf '\033[0;31m[CRIT]\033[0m %s\n' "$2"; PROBLEMS+=("$2"); RC=2 ;;
  esac
}
# grade value warn crit : echoes 0, 1 or 2 (higher is worse)
grade() { if [ "$1" -ge "$3" ]; then echo 2; elif [ "$1" -ge "$2" ]; then echo 1; else echo 0; fi; }

export LAG_WARN LAG_CRIT OPLOG_WARN
# Lines printed by the script look like: R|<severity>|<message>
out="$(mongosh_local --eval "$JS_AUTH"'
  const env = process.env, say = (s, m) => print("\nR|" + s + "|" + m);
  const s = rs.status(), me = s.members.find(m => m.self), p = s.members.find(m => m.stateStr === "PRIMARY");
  say(["PRIMARY", "SECONDARY"].includes(me.stateStr) ? 0 : 2, "This node is " + me.stateStr);
  say(p ? 0 : 2, p ? "Primary is " + p.name : "The replica set has NO PRIMARY");
  s.members.filter(m => !m.self && !(m.health === 1 && ["PRIMARY", "SECONDARY"].includes(m.stateStr)))
    .forEach(m => say(2, "Member " + m.name + " is " + m.stateStr));
  if (p && me.stateStr === "SECONDARY") {
    const lag = Math.max(0, Math.round((p.optimeDate - me.optimeDate) / 1000));
    say(lag >= +env.LAG_CRIT ? 2 : lag >= +env.LAG_WARN ? 1 : 0, "Replication lag " + lag + "s");
  }
  const c = db.serverStatus().connections, pct = Math.round(100 * c.current / (c.current + c.available));
  say(pct >= 80 ? 1 : 0, "Connections " + c.current + " (" + pct + "% of limit)");
  const o = db.getSiblingDB("local").getCollection("oplog.rs");
  const ts = d => o.find({}, { ts: 1 }).sort({ $natural: d }).limit(1).next().ts.getHighBits();
  const hours = (ts(-1) - ts(1)) / 3600;
  const st = db.getSiblingDB("local").runCommand({ collStats: "oplog.rs" });
  // A short window only matters once the oplog is full; a new cluster is simply young
  say(hours < +env.OPLOG_WARN && st.size > 0.9 * st.maxSize ? 1 : 0, "Oplog window " + hours.toFixed(1) + "h");
' 2>/dev/null)"
if grep -q '^R|' <<<"$out"; then
  while IFS='|' read -r _ sev msg; do report "$sev" "$msg"; done < <(grep '^R|' <<<"$out")
else
  report 2 "mongod on $NODE_HOST does not answer or refused the monitor login"
fi

used="$(df --output=pcent "$DB_PATH" | tail -1 | tr -dc 0-9)"
report "$(grade "$used" "$DISK_WARN" "$DISK_CRIT")" "Data disk ${used}% used"

end="$(date -d "$(openssl x509 -in "$TLS_DIR/server.pem" -noout -enddate | cut -d= -f2)" +%s)"
days=$(((end - $(date +%s)) / 86400))
report "$(grade "$((-days))" "-$CERT_WARN" "-$CERT_CRIT")" "TLS certificate expires in $days days"

if systemctl is-enabled -q mongodb-backup.timer 2>/dev/null; then
  if [ -n "$(find "$BACKUP_DIR" -name '*.archive.gz' -mmin "-$((BACKUP_MAX_AGE * 60))" 2>/dev/null | head -1)" ]; then
    report 0 "Backup is less than ${BACKUP_MAX_AGE}h old"
  else report 1 "No successful backup in the last ${BACKUP_MAX_AGE}h"; fi
fi

if [ "$RC" -gt 0 ] && [ -x "$OPS_DIR/alert.sh" ]; then
  sev=WARNING; [ "$RC" -eq 2 ] && sev=CRITICAL
  msg="$(printf '%s; ' "${PROBLEMS[@]}")"
  "$OPS_DIR/alert.sh" "$sev" "$NODE_HOST: ${msg%; }" || warn "alert.sh failed"
fi
exit "$RC"
