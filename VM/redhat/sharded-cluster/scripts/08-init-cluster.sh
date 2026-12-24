#!/usr/bin/env bash
# Run once on the FIRST router, after 07 ran for the config set and every shard.
# Creates the cluster users, adds the shards and sets the balancer window.
# Also used later to add a new shard. Safe to run again.
#   sudo ./scripts/08-init-cluster.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; check_topology; require_root; detect_os; detect_node
[ "$NODE_HOST" = "$(first_of mongos)" ] || die "Run this on $(first_of mongos), the first router"

ADMIN_PW="$(load_creds admin; printf '%s' "$MDB_PASSWORD")"
MONITOR_PW="$(load_creds monitor; printf '%s' "$MDB_PASSWORD")"
BACKUP_PW="$(load_creds backup; printf '%s' "$MDB_PASSWORD")"
APP_PW="$(load_creds app; printf '%s' "$MDB_PASSWORD")"
export ADMIN_PW MONITOR_PW BACKUP_PW APP_PW APP_DB APP_USER

info "Creating cluster users (stored on the config servers)"
mongosh_local --eval '
  const env = process.env, admin = db.getSiblingDB("admin");
  const login = () => { try { return admin.auth("admin", env.ADMIN_PW).ok === 1; } catch (e) { return false; } };
  if (!login()) {
    admin.createUser({ user: "admin", pwd: env.ADMIN_PW, roles: ["root"] });
    if (!login()) { print("Admin login failed"); quit(1); }
  }
  const ensure = (d, user, pwd, roles) => {
    const t = db.getSiblingDB(d);
    if (t.getUser(user)) t.updateUser(user, { pwd, roles }); else t.createUser({ user, pwd, roles });
    print("User ready: " + d + "." + user);
  };
  ensure("admin", "monitor", env.MONITOR_PW, ["clusterMonitor", { role: "read", db: "local" }]);
  ensure("admin", "backup", env.BACKUP_PW, ["backup", "clusterManager", "hostManager"]);
  ensure(env.APP_DB, env.APP_USER, env.APP_PW, [{ role: "readWrite", db: env.APP_DB }]);
' || die "User creation failed"

export MDB_USER=admin MDB_PASSWORD="$ADMIN_PW"
for s in $SHARD_SETS; do
  info "Adding shard $s"
  SHARD="$s" SEED="$s/$(set_hosts "$s")" mongosh_local --eval "$JS_AUTH"'
    const have = db.adminCommand({ listShards: 1 }).shards.map(x => x._id);
    if (have.includes(process.env.SHARD)) print("Already added");
    else { const r = sh.addShard(process.env.SEED); if (!r.ok) { print(JSON.stringify(r)); quit(1); } }
  ' || die "Could not add $s. Was 07 run on $(first_of "$s")?"
  log "Shard $s"
done

BSTART="${BALANCER_START:-}" BSTOP="${BALANCER_STOP:-}" mongosh_local --eval "$JS_AUTH"'
  const env = process.env, s = db.getSiblingDB("config").settings;
  if (env.BSTART && env.BSTOP) s.updateOne({ _id: "balancer" }, { $set: { activeWindow: { start: env.BSTART, stop: env.BSTOP } } }, { upsert: true });
  else s.updateOne({ _id: "balancer" }, { $unset: { activeWindow: "" } });
' >/dev/null || die "Could not set the balancer window"
log "Balancer window: ${BALANCER_START:-any time} ${BALANCER_STOP:-}"

cat <<MSG

Application connection string (routers only, no replicaSet option):
  mongodb://$APP_USER:<password>@$(router_hosts)/$APP_DB?tls=true&tlsCAFile=/path/to/ca.crt&authSource=$APP_DB&retryWrites=true&w=majority

Collections are NOT sharded yet. See "Shard your collections" in the guide.
MSG
