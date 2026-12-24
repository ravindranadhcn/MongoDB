#!/usr/bin/env bash
# Deletes the primary pod and times how long until writes work again.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
confirm_context
ADMIN_PW="$(secret ADMIN_PASSWORD)"
kc rollout status statefulset/mongodb --timeout=30s >/dev/null || die "Not all pods are ready. Not testing now."
primary="$(mongo_exec mongodb-0 "$rs_uri" 'print(db.hello().primary.split(".")[0])')"
[ -n "$primary" ] || die "No primary found"
other=mongodb-0; [ "$primary" = mongodb-0 ] && other=mongodb-1
read -rp "Delete primary pod $primary? Type 'failover': " a; [ "$a" = failover ] || die "Cancelled"
start=$(date +%s)
kc delete pod "$primary" --wait=false >/dev/null
sleep 2
mongo_exec "$other" "$rs_uri" "$JS_AUTH"'
  const c = db.getSiblingDB("kit_verify").failover, t0 = Date.now();
  for (;;) {
    try { c.insertOne({ at: new Date() }, { writeConcern: { w: "majority", wtimeout: 5000 } }); break; }
    catch (e) { if (Date.now() - t0 > 90000) { print(e.message); quit(1); } sleep(200); }
  }
  print("New primary: " + db.hello().primary);
  db.getSiblingDB("kit_verify").dropDatabase();' "ADMIN_PW=$ADMIN_PW" || die "No writable primary"
log "Writable again after about $(($(date +%s) - start))s"
kc rollout status statefulset/mongodb --timeout=10m
