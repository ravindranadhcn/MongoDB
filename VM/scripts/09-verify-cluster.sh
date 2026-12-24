#!/usr/bin/env bash
# End-to-end checks: members, replication, TLS, authentication, OS settings.
# Writes one small document to the "kit_verify" database, then drops it.
#   sudo ./scripts/09-verify-cluster.sh      (needs /etc/mongodb-ops/admin.env)
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os; detect_node
load_creds admin
FAILS=0
OUT="$(mktemp)"; trap 'rm -f "$OUT"' EXIT
check() { # description command...
  local d="$1"; shift
  if "$@" >"$OUT" 2>&1; then log "$d"
  else printf '\033[0;31m[FAIL]\033[0m %s\n' "$d"; sed 's/^/       /' "$OUT" | tail -5; FAILS=$((FAILS + 1)); fi
}

echo "== Members"
mongosh_rs --eval "$JS_AUTH"'
  const s = rs.status(); const p = s.members.find(m => m.stateStr === "PRIMARY");
  s.members.forEach(m => print("  " + m.name.padEnd(40) + m.stateStr.padEnd(12) + "lag " + (p ? Math.max(0, (p.optimeDate - m.optimeDate) / 1000) : "?") + "s"));' | grep '^  '

echo "== Replication"
check "One primary and two secondaries" mongosh_rs --eval "$JS_AUTH"'
  const st = rs.status().members.map(m => m.stateStr).sort().join(",");
  if (st !== "PRIMARY,SECONDARY,SECONDARY") { print(st); quit(1); }'
check "Write acknowledged by all three members" mongosh_rs --eval "$JS_AUTH"'
  const c = db.getSiblingDB("kit_verify").t;
  const r = c.insertOne({ at: new Date() }, { writeConcern: { w: 3, wtimeout: 15000 } });
  db.getSiblingDB("kit_verify").dropDatabase({ w: 3, wtimeout: 15000 });
  if (!r.acknowledged) quit(1);'
check "Default write concern is majority" mongosh_rs --eval "$JS_AUTH"'
  const d = db.adminCommand({ getDefaultRWConcern: 1 }).defaultWriteConcern;
  if (!d || d.w !== "majority") { print(JSON.stringify(d)); quit(1); }'
check "All members run $MONGO_VERSION" env WANT="$MONGO_VERSION" bash -c '
  . "'"$KIT_DIR"'/scripts/lib/common.sh"; load_config
  for h in "${NODE_HOSTS[@]}"; do
    v=$(mongosh "mongodb://$h:$MONGO_PORT/admin?directConnection=true" --tls --tlsCAFile "$TLS_DIR/ca.crt" --quiet --norc --eval "$JS_AUTH print(\"V=\" + db.version())" | sed -n "s/^.*V=//p")
    [ "$v" = "$WANT" ] || { echo "$h runs $v"; exit 1; }
  done'

echo "== Security"
no_tls() { ! mongosh "mongodb://$NODE_HOST:$MONGO_PORT/?directConnection=true&serverSelectionTimeoutMS=3000" --quiet --norc --eval 'db.hello()'; }
no_auth() { ! mongosh_local --eval 'db.adminCommand({ listDatabases: 1 }).databases.length'; }
old_tls() { ! openssl s_client -connect "$NODE_HOST:$MONGO_PORT" -tls1_1 </dev/null 2>&1 | grep -qE 'Cipher is [A-Z]+-'; }
check "Connections without TLS are refused" no_tls
check "Unauthenticated commands are refused" no_auth
check "TLS 1.1 is refused" old_tls
check "Private key readable by $MONGO_USER only" test "$(stat -c '%a %U' "$TLS_DIR/server.pem")" = "400 $MONGO_USER"

echo "== This node's operating system"
check "Transparent huge pages enabled" grep -q '\[always\]' /sys/kernel/mm/transparent_hugepage/enabled
check "vm.swappiness is 1 or 0" test "$(cat /proc/sys/vm/swappiness)" -le 1
check "mongod starts at boot" systemctl is-enabled mongod
check "Data directory is on XFS" test "$(findmnt -no FSTYPE --target "$DB_PATH")" = xfs
if timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -q yes; then log "Clock is synchronised"
else warn "Clock is not reported as synchronised: chronyc tracking"; fi

echo "== Startup warnings reported by mongod"
mongosh_local --eval "$JS_AUTH"'
  const w = db.adminCommand({ getLog: "startupWarnings" }).log.map(l => JSON.parse(l).msg);
  print(w.length ? w.map(m => "  - " + m).join("\n") : "  none");' | grep '^  '

echo
[ "$FAILS" -eq 0 ] || die "$FAILS check(s) failed"
log "Cluster verified"
