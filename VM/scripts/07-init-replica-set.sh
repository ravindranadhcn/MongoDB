#!/usr/bin/env bash
# Forms the replica set and creates the admin, monitor, backup and app users.
# Run ONCE, on NODE 1 only, after mongod is running on all three nodes.
#   sudo ./scripts/07-init-replica-set.sh
# Passwords are generated and saved in /etc/mongodb-ops/*.env (root only).
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os; detect_node
[ "$NODE_NUM" -eq 1 ] || die "Run this on node 1 ($NODE1_HOST) only"

for h in "${NODE_HOSTS[@]}"; do
  mongosh "mongodb://$h:$MONGO_PORT/?directConnection=true&serverSelectionTimeoutMS=5000" --tls --tlsCAFile "$TLS_DIR/ca.crt" \
    --quiet --norc --eval 'quit(db.hello().ok ? 0 : 1)' >/dev/null 2>&1 ||
    die "Cannot reach mongod on $h:$MONGO_PORT with TLS. Check DNS, the firewall and that step 06 ran there."
  log "Reachable: $h:$MONGO_PORT"
done

install -d -m 700 "$OPS_DIR"
umask 077
make_creds() { # name user : keeps an existing file so that a re-run is safe
  [ -f "$OPS_DIR/$1.env" ] || printf "MDB_USER='%s'\nMDB_PASSWORD='%s'\n" "$2" "$(openssl rand -hex 24)" > "$OPS_DIR/$1.env"
}
make_creds admin admin; make_creds monitor monitor; make_creds backup backup; make_creds app "$APP_USER"
cred() { ( . "$OPS_DIR/$1.env"; printf '%s' "$MDB_PASSWORD" ); }

export REPLSET SEEDS APP_DB APP_USER
ADMIN_PW="$(cred admin)" MONITOR_PW="$(cred monitor)" BACKUP_PW="$(cred backup)" APP_PW="$(cred app)"
export ADMIN_PW MONITOR_PW BACKUP_PW APP_PW

info "Initiating replica set $REPLSET"
mongosh_local --eval '
  const env = process.env;
  const h = db.hello();
  if (h.setName) { print("Replica set already initiated"); }
  else {
    const members = env.SEEDS.split(",").map((host, i) => ({ _id: i, host, priority: 1, votes: 1 }));
    const r = rs.initiate({ _id: env.REPLSET, members });
    if (!r.ok) { print(JSON.stringify(r)); quit(1); }
  }' || die "rs.initiate failed"

info "Waiting for this node to become primary"
state=""
for _ in $(seq 1 60); do
  state="$(mongosh_local --eval 'const h = db.hello(); print(h.isWritablePrimary ? "primary" : (h.primary || "none"))' 2>/dev/null || true)"
  [ "$state" = primary ] && break
  sleep 2
done
[ "$state" = primary ] || die "Node 1 is not primary (primary: ${state:-unknown}). The first user must be created on the primary. See Troubleshooting."
log "Replica set is up; node 1 is primary"

# The first user is created through the localhost exception, which closes itself
# as soon as that user exists. Everything after it is authenticated.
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
  ensure("admin", "backup", env.BACKUP_PW, ["backup"]);
  ensure(env.APP_DB, env.APP_USER, env.APP_PW, [{ role: "readWrite", db: env.APP_DB }]);
' || die "User creation failed"

# shellcheck disable=SC2016
info "Waiting for all three members to be healthy"
export MDB_USER=admin MDB_PASSWORD="$ADMIN_PW"
ok=no
for _ in $(seq 1 60); do
  n="$(mongosh_local --eval "$JS_AUTH"' print("N=" + rs.status().members.filter(m => m.health === 1 && ["PRIMARY","SECONDARY"].includes(m.stateStr)).length)' 2>/dev/null | sed -n 's/^.*N=//p' || true)"
  if [ "$n" = 3 ]; then ok=yes; break; fi
  sleep 3
done
[ "$ok" = yes ] || die "Not all members became healthy. Run 09-verify-cluster.sh and see Troubleshooting."
log "All three members are healthy"

cat <<MSG

Passwords were generated and saved, readable by root only:
  $OPS_DIR/admin.env    administrator: store in your password vault, then delete this file
  $OPS_DIR/app.env      application:   give to the application team, then delete this file
  $OPS_DIR/monitor.env  health checks: copy to nodes 2 and 3
  $OPS_DIR/backup.env   backups:       copy to the backup node only

Application connection string (put the password in your secret store):
  mongodb://$APP_USER:<password>@$SEEDS/$APP_DB?replicaSet=$REPLSET&tls=true&tlsCAFile=/path/to/ca.crt&authSource=$APP_DB&retryWrites=true&w=majority
MSG
