#!/usr/bin/env bash
# Checks replica sets, routers, sharded writes and security. Creates and drops "kit_verify".
set -euo pipefail
. "$(dirname "$0")/lib.sh"
confirm_context
ADMIN_PW="$(secret ADMIN_PASSWORD)"; FAILS=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then log "$d"; else printf '\033[0;31m[FAIL]\033[0m %s\n' "$d"; FAILS=$((FAILS + 1)); fi; }
for s in cfg $SHARDS; do
  check "$s: one primary, two secondaries" run_js "$(pod_name "$s" 0)" "$(set_uri "$s")" \
    "$AUTH"' if (rs.status().members.map(m => m.stateStr).sort().join() !== "PRIMARY,SECONDARY,SECONDARY") quit(1);' "ADMIN_PW=$ADMIN_PW"
done
for i in 0 1; do
  check "mongos-$i sees every shard" run_js "mongos-$i" "$(local_uri mongos)" \
    "$AUTH"' const have = db.adminCommand({ listShards: 1 }).shards.map(s => s._id); if (process.env.EXPECT.split(" ").some(s => !have.includes(s))) quit(1);' \
    "ADMIN_PW=$ADMIN_PW" "EXPECT=$SHARDS"
done
check "A sharded collection stores data on every shard" router_js '
  const d = db.getSiblingDB("kit_verify");
  try {
    sh.shardCollection("kit_verify.t", { k: "hashed" });
    d.t.insertMany(Array.from({ length: 2000 }, (_, k) => ({ k })), { writeConcern: { w: "majority", wtimeout: 30000 } });
    const used = d.t.aggregate([{ $collStats: { count: {} } }]).toArray().filter(x => x.count > 0).map(x => x.shard);
    if (d.t.countDocuments() !== 2000 || process.env.EXPECT.split(" ").some(s => !used.includes(s))) quit(1);
  } finally { d.dropDatabase(); }' "EXPECT=$SHARDS"
no_tls() { ! kc exec mongos-0 -c mongos -- mongosh "mongodb://127.0.0.1:27017/?directConnection=true&serverSelectionTimeoutMS=3000" --quiet --norc --eval 'db.hello()'; }
no_auth() { ! run_js mongos-0 "$(local_uri mongos)" 'db.adminCommand({ listDatabases: 1 }).databases.length'; }
check "Connections without TLS are refused" no_tls
check "Unauthenticated commands are refused" no_auth
for s in cfg $SHARDS mongos; do
  check "$s pods are on different worker nodes" test "$(kc get pods -l component="$s" -o 'jsonpath={range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | grep -c .)" -eq "$(set_size "$s")"
done
[ "$FAILS" -eq 0 ] || die "$FAILS check(s) failed"
log "Cluster verified"
