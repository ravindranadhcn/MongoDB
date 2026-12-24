#!/usr/bin/env bash
# Restores a backup made by backup.sh into the running replica set.
#   sudo restore.sh <archive.gz>                     full restore, replaces collections (not users)
#   sudo restore.sh <archive.gz> --ns 'appdb.orders' restore only this namespace
#   sudo restore.sh <archive.gz> --ns 'appdb.*' --to 'appdb_check.*'
#                                                    restore next to the live data
# Needs /etc/mongodb-ops/admin.env.
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root "$@"; load_creds admin
[ $# -ge 1 ] || { sed -n '3,7p' "$0" | sed 's/^# //'; exit 1; }
archive="$1"; shift
NS=""; TO=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ns) NS="${2:?--ns needs a value}"; shift 2 ;;
    --to) TO="${2:?--to needs a value}"; shift 2 ;;
    *) die "Unknown option: $1" ;;
  esac
done
if [ -n "$TO" ] && [ -z "$NS" ]; then die "--to needs --ns"; fi
[ -r "$archive" ] || die "Cannot read $archive"
if [ -f "$archive.sha256" ]; then
  (cd "$(dirname "$archive")" && sha256sum -c --quiet "$(basename "$archive").sha256") || die "Checksum mismatch: the archive is damaged"
  log "Checksum verified"
else warn "No checksum file next to the archive"; gzip -t "$archive"; fi

args=(--gzip --archive="$archive" --writeConcern='{w:"majority"}' --stopOnError)
if [ -n "$TO" ]; then
  args+=(--nsInclude="$NS" --nsFrom="$NS" --nsTo="$TO"); what="$NS into $TO (live data untouched)"
elif [ -n "$NS" ]; then
  args+=(--nsInclude="$NS" --drop); what="$NS, REPLACING the live collection(s)"
else
  # Users stay as they are: replacing them would also delete the login used here
  args+=(--drop --oplogReplay --nsExclude='admin.system.*'); what="ALL DATA, REPLACING every collection found in the backup (users are not changed)"
fi
echo "Cluster: $REPLSET ($SEEDS)"
echo "Restore: $what"
read -rp "Type the replica set name to continue: " answer
[ "$answer" = "$REPLSET" ] || die "Cancelled"

umask 077
conf="$(mktemp)"
cleanup() {
  rm -f "$conf"
  if [ -n "${ROLE_ADDED:-}" ]; then
    mongosh_rs --eval "$JS_AUTH"' const a = db.getSiblingDB("admin");
      if (a.getUser("kit_restore")) a.dropUser("kit_restore");
      if (a.getRole("kitOplogReplay")) a.dropRole("kitOplogReplay");' >/dev/null || warn "Remove user kit_restore and role kitOplogReplay from admin by hand"
  fi
}
trap cleanup EXIT
RUSER="$MDB_USER"; RPASS="$MDB_PASSWORD"
if [ -z "$NS" ]; then
  # Replaying the oplog needs more than "root", so use a temporary user for it
  RUSER=kit_restore; RPASS="$(openssl rand -hex 24)"; ROLE_ADDED=yes
  RPASS="$RPASS" mongosh_rs --eval "$JS_AUTH"' const a = db.getSiblingDB("admin");
    if (a.getUser("kit_restore")) a.dropUser("kit_restore");
    if (a.getRole("kitOplogReplay")) a.dropRole("kitOplogReplay");
    a.createRole({ role: "kitOplogReplay", privileges: [{ resource: { anyResource: true }, actions: ["anyAction"] }], roles: [] });
    a.createUser({ user: "kit_restore", pwd: process.env.RPASS, roles: ["root", "kitOplogReplay"] });' >/dev/null || die "Could not create the temporary restore user"
fi
echo "uri: \"mongodb://$RUSER:$RPASS@$SEEDS/?replicaSet=$REPLSET&authSource=admin&tls=true&tlsCAFile=$TLS_DIR/ca.crt\"" > "$conf"
mongorestore --config="$conf" "${args[@]}"
log "Restore finished"
