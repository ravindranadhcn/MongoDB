#!/usr/bin/env bash
# Health of this server, and on routers of the whole cluster.
# Exit 0 ok, 1 warning, 2 critical. Calls /etc/mongodb-ops/alert.sh if present.
set -uo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root; detect_os; detect_node; load_creds monitor

RC=0; PROBLEMS=()
report() { # severity message
  case "$1" in
    0) log "$2" ;;
    1) warn "$2"; PROBLEMS+=("$2"); [ "$RC" -lt 1 ] && RC=1 ;;
    2) printf '\033[0;31m[CRIT]\033[0m %s\n' "$2"; PROBLEMS+=("$2"); RC=2 ;;
  esac
}
grade() { if [ "$1" -ge "$3" ]; then echo 2; elif [ "$1" -ge "$2" ]; then echo 1; else echo 0; fi; }
# Runs a script on this server; lines "R|severity|message" become report entries
run_js() {
  local out
  out="$(mongosh_local --eval "$JS_AUTH const say = (s, m) => print('\\nR|' + s + '|' + m); $1" 2>/dev/null)"
  if ! grep -q '^R|' <<<"$out"; then report 2 "$SERVICE on $NODE_HOST does not answer or refused the monitor login"; return; fi
  while IFS='|' read -r _ sev msg; do report "$sev" "$msg"; done < <(grep '^R|' <<<"$out")
}

if [ "$ROLE" = mongos ]; then
  run_js '
    const shards = db.adminCommand({ listShards: 1 }).shards;
    say(0, "Shards: " + shards.map(x => x._id).join(", "));
    shards.filter(x => x.state !== 1).forEach(x => say(2, "Shard " + x._id + " is not fully added"));
    const b = db.adminCommand({ balancerStatus: 1 });
    say(b.mode === "off" ? 1 : 0, "Balancer mode " + b.mode);'
else
  run_js '
    const s = rs.status(), me = s.members.find(m => m.self), p = s.members.find(m => m.stateStr === "PRIMARY");
    say(["PRIMARY", "SECONDARY"].includes(me.stateStr) ? 0 : 2, "This node is " + me.stateStr);
    say(p ? 0 : 2, p ? "Primary is " + p.name : s.set + " has NO PRIMARY");
    s.members.filter(m => !m.self && !(m.health === 1 && ["PRIMARY", "SECONDARY"].includes(m.stateStr)))
      .forEach(m => say(2, "Member " + m.name + " is " + m.stateStr));
    if (p && me.stateStr === "SECONDARY") {
      const lag = Math.max(0, Math.round((p.optimeDate - me.optimeDate) / 1000));
      say(lag >= 60 ? 2 : lag >= 10 ? 1 : 0, "Replication lag " + lag + "s");
    }'
  used="$(df --output=pcent "$DB_PATH" | tail -1 | tr -dc 0-9)"
  report "$(grade "$used" 75 90)" "Data disk ${used}% used"
fi

end="$(date -d "$(openssl x509 -in "$TLS_DIR/server.pem" -noout -enddate | cut -d= -f2)" +%s)"
days=$(((end - $(date +%s)) / 86400))
report "$(grade "$((-days))" -30 -7)" "TLS certificate expires in $days days"

if [ "$NODE_HOST" = "${BACKUP_HOST:-}" ]; then
  if ! systemctl is-enabled -q mongodb-backup.timer 2>/dev/null; then report 1 "No backup is scheduled"
  elif [ -n "$(find "$BACKUP_DIR" -name '*.archive.gz' -mmin -1560 2>/dev/null | head -1)" ]; then report 0 "Backup is less than 26h old"
  else report 1 "No successful backup in the last 26h"; fi
fi

if [ "$RC" -gt 0 ] && [ -x "$OPS_DIR/alert.sh" ]; then
  sev=WARNING; [ "$RC" -eq 2 ] && sev=CRITICAL
  msg="$(printf '%s; ' "${PROBLEMS[@]}")"
  "$OPS_DIR/alert.sh" "$sev" "$NODE_HOST: ${msg%; }" || warn "alert.sh failed"
fi
exit "$RC"
