#!/bin/bash
# Fails (and so fails the Job) when any replica set or router needs attention.
set -uo pipefail
rc=0
run() { mongosh "$1" --tls --tlsCAFile /etc/mongodb/tls/ca.crt --quiet --norc --eval "db.getSiblingDB('admin').auth('monitor', process.env.MONITOR_PASSWORD); $2" || rc=1; }
rsjs='const s = rs.status(); const bad = s.members.filter(m => !(m.health === 1 && ["PRIMARY","SECONDARY"].includes(m.stateStr)));
const p = s.members.find(m => m.stateStr === "PRIMARY");
const lag = p ? s.members.filter(m => (p.optimeDate - m.optimeDate) / 1000 >= 60) : [];
print(s.set + ": " + s.members.map(m => m.stateStr).join()); if (!p || bad.length || lag.length) quit(1);'
for spec in $SETS; do run "mongodb://${spec#*=}/admin?replicaSet=${spec%%=*}" "$rsjs"; done
run "mongodb://$ROUTERS/admin" 'const n = db.adminCommand({ listShards: 1 }).shards.length; print("router sees " + n + " shards"); if (n < 1) quit(1);'
exit $rc
