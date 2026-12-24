#!/usr/bin/env bash
# Restores from the backup volume.
#   restore.sh --list
#   restore.sh <file.archive.gz> --ns 'appdb.*' --to 'appdb_check.*'   next to live data (safe)
#   restore.sh <file.archive.gz> --ns 'appdb.orders'                   replace these collections
#   restore.sh <file.archive.gz> --all                                 replace all data (not users)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
usage() { sed -n '2,7p' "$0" | sed 's/^# //'; exit 1; }
[ $# -ge 1 ] || usage
FILE="$1"; shift; NSI=""; TO=""; ALL=no
while [ $# -gt 0 ]; do
  case "$1" in
    --ns) NSI="${2:?}"; shift 2 ;;
    --to) TO="${2:?}"; shift 2 ;;
    --all) ALL=yes; shift ;;
    *) usage ;;
  esac
done
if [ "$FILE" != --list ]; then
  [[ "$FILE" =~ ^[A-Za-z0-9._-]+$ ]] || die "Give the file name only, as shown by --list"
  if [ "$ALL" = no ] && [ -z "$NSI" ]; then usage; fi
  if [ "$ALL" = yes ] && [ -n "$NSI$TO" ]; then die "--all cannot be combined with --ns or --to"; fi
  if [ -n "$TO" ] && [ -z "$NSI" ]; then die "--to needs --ns"; fi
fi
confirm_context
not_converted
ADMIN_PW="$(secret ADMIN_PASSWORD)"
POD=mongodb-restore; USER_ADDED=no
cleanup() {
  if [ "$USER_ADDED" = yes ]; then
    mongo_exec mongodb-0 "$rs_uri" "$JS_AUTH"' const a = db.getSiblingDB("admin");
      if (a.getUser("kit_restore")) a.dropUser("kit_restore");
      if (a.getRole("kitOplogReplay")) a.dropRole("kitOplogReplay");' "ADMIN_PW=$ADMIN_PW" >/dev/null ||
      echo "Remove user kit_restore and role kitOplogReplay from admin by hand" >&2
  fi
  kc delete pod "$POD" --ignore-not-found --wait=false >/dev/null
}
trap cleanup EXIT

# A temporary pod with the backup volume. It waits if a backup job is using it.
kc apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: $POD
  labels: {role: mongodb-client}
spec:
  restartPolicy: Never
  activeDeadlineSeconds: 14400
  automountServiceAccountToken: false
  securityContext: {runAsNonRoot: true, runAsUser: 999, runAsGroup: 999, fsGroup: 999, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: restore
      image: mongo:9.0.9
      command: [sleep, "14400"]
      env: [{name: HOME, value: /tmp}]
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      resources: {requests: {cpu: 250m, memory: 512Mi}, limits: {memory: 2Gi}}
      volumeMounts:
        - {name: backup, mountPath: /backup}
        - {name: ca, mountPath: /etc/mongodb/tls, readOnly: true}
  volumes:
    - {name: backup, persistentVolumeClaim: {claimName: mongodb-backup}}
    - {name: ca, secret: {secretName: mongodb-tls, items: [{key: ca.crt, path: ca.crt}]}}
YAML
kc wait --for=condition=Ready "pod/$POD" --timeout=5m >/dev/null

if [ "$FILE" = --list ]; then kc exec "$POD" -- ls -lh /backup; exit 0; fi
kc exec "$POD" -- bash -c 'cd /backup && sha256sum -c --quiet "$1.sha256"' _ "$FILE" || die "Missing file or checksum mismatch"

args=(--gzip "--archive=/backup/$FILE" '--writeConcern={w:"majority"}' --stopOnError)
if [ -n "$TO" ]; then args+=("--nsInclude=$NSI" "--nsFrom=$NSI" "--nsTo=$TO"); what="$NSI into $TO (live data untouched)"
elif [ -n "$NSI" ]; then args+=("--nsInclude=$NSI" --drop); what="$NSI, REPLACING the live collections"
else args+=(--drop --oplogReplay '--nsExclude=admin.system.*'); what="ALL DATA, REPLACING every collection in the backup"; fi
echo "Restore: $what"
read -rp "Type $RS to continue: " a; [ "$a" = "$RS" ] || die "Cancelled"

RUSER=admin; RPASS="$ADMIN_PW"
if [ "$ALL" = yes ]; then
  # Replaying the oplog needs more than "root": use a temporary user
  RUSER=kit_restore; RPASS="$(openssl rand -hex 24)"; USER_ADDED=yes
  mongo_exec mongodb-0 "$rs_uri" "$JS_AUTH"' const a = db.getSiblingDB("admin");
    if (a.getUser("kit_restore")) a.dropUser("kit_restore");
    if (a.getRole("kitOplogReplay")) a.dropRole("kitOplogReplay");
    a.createRole({ role: "kitOplogReplay", privileges: [{ resource: { anyResource: true }, actions: ["anyAction"] }], roles: [] });
    a.createUser({ user: "kit_restore", pwd: process.env.RPASS, roles: ["root", "kitOplogReplay"] });' \
    "ADMIN_PW=$ADMIN_PW" "RPASS=$RPASS" >/dev/null || die "Could not create the temporary user"
fi
printf 'uri: "mongodb://%s:%s@%s/?replicaSet=%s&authSource=admin&tls=true&tlsCAFile=/etc/mongodb/tls/ca.crt"\n' \
  "$RUSER" "$RPASS" "$SEEDS" "$RS" | kc exec -i "$POD" -- bash -c 'umask 077; cat > /tmp/restore.yaml'
kc exec "$POD" -- mongorestore --config=/tmp/restore.yaml "${args[@]}"
log "Restore finished"
