#!/usr/bin/env bash
# Run on the FIRST server of the config set and of every shard (not on routers).
# Order: the config set first, then the shards.
#   sudo ./scripts/07-init-replica-set.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; check_topology; require_root; detect_os; detect_node
[ "$ROLE" != mongos ] || die "Not for routers. Use 08-init-cluster.sh."
[ "$NODE_HOST" = "$(first_of "$SET")" ] || die "Run this on $(first_of "$SET"), the first server of $SET"

IFS=',' read -ra members <<<"$(set_hosts "$SET")"
for h in "${members[@]}"; do
  msh "mongodb://$h/?directConnection=true&serverSelectionTimeoutMS=5000" --eval 'quit(db.hello().ok ? 0 : 1)' >/dev/null 2>&1 ||
    die "Cannot reach $h with TLS. Check DNS, firewalls and that step 06 ran there."
  log "Reachable: $h"
done

export SET ROLE HOSTS; HOSTS="$(set_hosts "$SET")"
info "Initiating $SET"
# On a shard the first member gets priority 2 for a while, so the users can be
# created here. Config servers need no local users, so all are equal there.
mongosh_local --eval '
  const env = process.env;
  if (db.hello().setName) { print("Already initiated"); }
  else {
    const cfg = { _id: env.SET, members: env.HOSTS.split(",").map((host, i) => ({ _id: i, host, priority: env.ROLE === "shard" && i === 0 ? 2 : 1 })) };
    if (env.ROLE === "config") cfg.configsvr = true;
    const r = rs.initiate(cfg);
    if (!r.ok) { print(JSON.stringify(r)); quit(1); }
  }' || die "rs.initiate failed"

info "Waiting for a primary"
state=""
for _ in $(seq 1 90); do
  state="$(mongosh_local --eval 'const h = db.hello(); print((process.env.ROLE === "config" ? h.primary : h.isWritablePrimary) ? "primary" : "waiting")' 2>/dev/null || true)"
  [ "$state" = primary ] && break
  sleep 2
done
[ "$state" = primary ] || die "No usable primary (a shard needs $NODE_HOST to be primary). Check the logs, then run this again."

if [ "$ROLE" = config ]; then
  log "Config replica set $SET is up. Cluster users are created later by 08-init-cluster.sh."
  exit 0
fi

# Shard-local users, for maintenance and health checks on the shard itself.
# Creating the first one closes the localhost exception on this shard.
ADMIN_PW="$(load_creds admin; printf '%s' "$MDB_PASSWORD")"
MONITOR_PW="$(load_creds monitor; printf '%s' "$MDB_PASSWORD")"
export ADMIN_PW MONITOR_PW
mongosh_local --eval '
  const env = process.env, admin = db.getSiblingDB("admin");
  const login = () => { try { return admin.auth("admin", env.ADMIN_PW).ok === 1; } catch (e) { return false; } };
  if (!login()) {
    admin.createUser({ user: "admin", pwd: env.ADMIN_PW, roles: ["root"] });
    if (!login()) { print("Admin login failed"); quit(1); }
  }
  if (!admin.getUser("monitor")) admin.createUser({ user: "monitor", pwd: env.MONITOR_PW, roles: ["clusterMonitor", { role: "read", db: "local" }] });
  const cfg = rs.conf();
  if (cfg.members.some(m => m.priority !== 1)) { cfg.members.forEach(m => m.priority = 1); rs.reconfig(cfg); }
' || die "User setup failed"
log "Shard $SET is up with shard-local users"
