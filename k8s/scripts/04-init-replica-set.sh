#!/usr/bin/env bash
# Forms the replica set and creates the users. Run once; safe to run again.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
confirm_context
not_converted
ADMIN_PW="$(secret ADMIN_PASSWORD)"; MONITOR_PW="$(secret MONITOR_PASSWORD)"
BACKUP_PW="$(secret BACKUP_PASSWORD)"; APP_PW="$(secret APP_PASSWORD)"
APP_USER="$(secret APP_USER)"; APP_DB="$(secret APP_DB)"

mongo_exec mongodb-0 "$local_uri" '
  if (db.hello().setName) { print("Replica set already initiated"); }
  else {
    const members = process.env.SEEDS.split(",").map((host, i) => ({ _id: i, host }));
    const r = rs.initiate({ _id: process.env.RS, members });
    if (!r.ok) { print(JSON.stringify(r)); quit(1); }
  }' "RS=$RS" "SEEDS=$SEEDS" || die "rs.initiate failed"

info "Waiting for mongodb-0 to become primary"
state=""
for _ in $(seq 1 60); do
  state="$(mongo_exec mongodb-0 "$local_uri" 'print(db.hello().isWritablePrimary ? "primary" : "waiting")' 2>/dev/null || true)"
  [ "$state" = primary ] && break
  sleep 3
done
[ "$state" = primary ] || die "mongodb-0 is not primary. Delete the current primary pod, then run this again."

# The first user uses the localhost exception, which closes once it exists
mongo_exec mongodb-0 "$local_uri" '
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
' "ADMIN_PW=$ADMIN_PW" "MONITOR_PW=$MONITOR_PW" "BACKUP_PW=$BACKUP_PW" "APP_PW=$APP_PW" \
  "APP_USER=$APP_USER" "APP_DB=$APP_DB" || die "User creation failed"
log "Replica set $RS is configured. Run 05-verify.sh."
