#!/usr/bin/env bash
# Controlled failover: asks the primary to step down and times the election.
# Run it before go-live and then regularly, in an agreed window.
#   sudo failover-test.sh          (needs /etc/mongodb-ops/admin.env)
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root; load_creds admin
primary() { mongosh_rs --eval 'print("P=" + db.hello().primary)' 2>/dev/null | sed -n 's/^.*P=//p'; }

old="$(primary)"; [ -n "$old" ] || die "No primary found"
healthy="$(mongosh_rs --eval "$JS_AUTH"' print("N=" + rs.status().members.filter(m => m.health === 1).length)' | sed -n 's/^.*N=//p')"
[ "$healthy" = 3 ] || die "Only ${healthy:-0} of 3 members are healthy. Not testing failover now."
echo "Current primary: $old. Writes will pause for a few seconds."
read -rp "Type 'failover' to continue: " a; [ "$a" = failover ] || die "Cancelled"

mongosh "mongodb://$old/admin?directConnection=true" --tls --tlsCAFile "$TLS_DIR/ca.crt" --quiet --norc \
  --eval "$JS_AUTH"' db.adminCommand({ replSetStepDown: 60, secondaryCatchUpPeriodSecs: 10 })' >/dev/null || die "Step down was refused"

# A majority write that succeeds proves that the new primary is usable
mongosh_rs --eval "$JS_AUTH"'
  const t0 = Date.now(), c = db.getSiblingDB("kit_verify").failover;
  for (;;) {
    try { c.insertOne({ at: new Date() }, { writeConcern: { w: "majority", wtimeout: 5000 } }); break; }
    catch (e) { if (Date.now() - t0 > 60000) { print("No writable primary after 60s: " + e.message); quit(1); } sleep(100); }
  }
  print("  Writable again " + ((Date.now() - t0) / 1000).toFixed(1) + "s after the step-down returned");
  db.getSiblingDB("kit_verify").dropDatabase();' | grep '^  ' || die "Failover did not complete"
new="$(primary)"
[ "$new" != "$old" ] || die "The primary did not change"
log "Failover: $old -> $new"
