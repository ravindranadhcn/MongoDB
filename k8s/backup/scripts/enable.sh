#!/usr/bin/env bash
# Turns on continuous backup with point-in-time recovery (Percona Backup for MongoDB).
#   enable.sh <replica-set|sharded|converted> [storage.yaml]
# Creates the pbm user, adds a pbm-agent sidecar to every data pod (rolling restart),
# and, when a storage file is given, configures storage, takes a first backup and
# starts the oplog stream.
set -euo pipefail
. "$(dirname "$0")/env.sh" "${1:-}"
STORAGE="${2:-}"
[ -z "$STORAGE" ] || [ -r "$STORAGE" ] || die "Cannot read $STORAGE"
confirm_context
if ! kc get secret mongodb-pbm >/dev/null 2>&1; then
  umask 077; f="$(mktemp)"; trap 'rm -f "$f"' EXIT
  echo "PBM_PASSWORD=$(openssl rand -hex 24)" > "$f"
  kc create secret generic mongodb-pbm --from-env-file="$f" >/dev/null
  log "Secret mongodb-pbm (copy it to your vault)"
fi
PBM_PW="$(kc get secret mongodb-pbm -o 'jsonpath={.data.PBM_PASSWORD}' | base64 --decode)"
ADMIN_PW="$(secret ADMIN_PASSWORD)"

# This role can do anything in the database: protect its password like admin's
USER_JS="$AUTH"'
  const a = db.getSiblingDB("admin");
  if (!a.getRole("pbmAnyAction")) a.createRole({ role: "pbmAnyAction", roles: [], privileges: [{ resource: { anyResource: true }, actions: ["anyAction"] }] });
  const roles = [{ db: "admin", role: "readWrite", collection: "" }, { db: "admin", role: "backup" }, { db: "admin", role: "clusterMonitor" }, { db: "admin", role: "restore" }, { db: "admin", role: "pbmAnyAction" }];
  if (a.getUser("pbm")) a.updateUser("pbm", { pwd: process.env.PBM_PW, roles }); else a.createUser({ user: "pbm", pwd: process.env.PBM_PW, roles });'
for s in $PBM_SETS; do
  if [ "$s" = cfg ]; then pod=mongos-0; uri="$(local_uri mongos)"   # stored on the config servers
  else pod="$(pod_name "$s" 0)"; uri="$(set_uri "$s")"; fi
  run_js "$pod" "$uri" "$USER_JS" "ADMIN_PW=$ADMIN_PW" "PBM_PW=$PBM_PW" || die "Could not create the pbm user for $s"
  log "pbm user: $s"
done

kubectl apply -k "$BACKUP_DIR/$MODE"
for s in $PBM_SETS; do case "$s" in rs-prod) wait_ready mongodb ;; *) wait_ready "$s" ;; esac; done

if [ -n "$STORAGE" ]; then
  kc exec -i "$CTL_POD" -c pbm-agent -- sh -c 'umask 077; cat > /tmp/storage.yaml' < "$STORAGE"
  pbm config --file /tmp/storage.yaml >/dev/null; kc exec "$CTL_POD" -c pbm-agent -- rm -f /tmp/storage.yaml
  log "Storage configured"
  sleep 15
  pbm status
  pbm backup --wait
  pbm config --set pitr.enabled=true
  log "Continuous backup is on. Check 'pbm.sh $MODE list' in a few minutes."
else
  echo "Sidecars are running. Run again with a storage file to configure storage and start."
fi
