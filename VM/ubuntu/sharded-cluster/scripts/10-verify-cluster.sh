#!/usr/bin/env bash
# End-to-end checks, run on a router. Creates and drops the "kit_verify" database.
#   sudo ./scripts/10-verify-cluster.sh      (needs /etc/mongodb-ops/admin.env)
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; check_topology; require_root; detect_os; detect_node
[ "$ROLE" = mongos ] || die "Run this on a router"
load_creds admin
FAILS=0
OUT="$(mktemp)"; trap 'rm -f "$OUT"' EXIT
check() { # description command...
  local d="$1"; shift
  if "$@" >"$OUT" 2>&1; then log "$d"
  else printf '\033[0;31m[FAIL]\033[0m %s\n' "$d"; tail -5 "$OUT" | sed 's/^/       /'; FAILS=$((FAILS + 1)); fi
}

echo "== Replica sets"
for s in $CONFIG_SET $SHARD_SETS; do
  check "$s: one primary and two secondaries" mongosh_set "$s" --eval "$JS_AUTH"'
    const st = rs.status().members.map(m => m.stateStr).sort().join();
    if (st !== "PRIMARY,SECONDARY,SECONDARY") { print(st); quit(1); }'
done

echo "== Routers"
IFS=',' read -ra routers <<<"$(router_hosts)"
for h in "${routers[@]}"; do
  check "$h answers and sees all shards" env EXPECT="$SHARD_SETS" mongosh "mongodb://$h/admin" --tls --tlsCAFile "$TLS_DIR/ca.crt" --quiet --norc --eval "$JS_AUTH"'
    if (db.hello().msg !== "isdbgrid") quit(1);
    const have = db.adminCommand({ listShards: 1 }).shards.map(x => x._id);
    const missing = process.env.EXPECT.split(" ").filter(s => !have.includes(s));
    if (missing.length) { print("Missing: " + missing); quit(1); }'
done

echo "== Data path"
check "A sharded collection stores data on every shard" env EXPECT="$SHARD_SETS" mongosh "mongodb://$(router_hosts)/admin" --tls --tlsCAFile "$TLS_DIR/ca.crt" --quiet --norc --eval "$JS_AUTH"'
  const d = db.getSiblingDB("kit_verify");
  try {
    sh.shardCollection("kit_verify.t", { k: "hashed" });
    d.t.insertMany(Array.from({ length: 2000 }, (_, k) => ({ k })), { writeConcern: { w: "majority", wtimeout: 30000 } });
    const n = d.t.countDocuments();
    const used = d.t.aggregate([{ $collStats: { count: {} } }]).toArray().filter(x => x.count > 0).map(x => x.shard);
    const empty = process.env.EXPECT.split(" ").filter(s => !used.includes(s));
    if (n !== 2000 || empty.length) { print("count=" + n + " shards without data: " + empty); quit(1); }
  } finally { d.dropDatabase(); }'

echo "== Security"
no_tls() { ! mongosh "mongodb://$NODE_HOST:$PORT/?directConnection=true&serverSelectionTimeoutMS=3000" --quiet --norc --eval 'db.hello()'; }
no_auth() { ! mongosh_local --eval 'db.adminCommand({ listDatabases: 1 }).databases.length'; }
check "Connections without TLS are refused" no_tls
check "Unauthenticated commands are refused" no_auth

echo
[ "$FAILS" -eq 0 ] || die "$FAILS check(s) failed"
log "Cluster verified"
