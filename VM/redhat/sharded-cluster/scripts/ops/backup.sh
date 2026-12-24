#!/usr/bin/env bash
# Cluster backup through the routers, following MongoDB's database-dump procedure.
# BACKUP_MODE=locked: stop balancer, block writes (fsyncLock), dump, unlock.
# BACKUP_MODE=online: dump without blocking; NOT consistent.
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root; load_creds backup
case "${BACKUP_MODE:-}" in locked|online) ;; *) die "Set BACKUP_MODE to locked or online in cluster.env" ;; esac
umask 077
mkdir -p "$BACKUP_DIR"
exec 9>"$BACKUP_DIR/.lock"; flock -n 9 || die "Another backup is running"
out="$BACKUP_DIR/$CLUSTER_NAME-$BACKUP_MODE-$(date -u +%Y%m%dT%H%M%SZ).archive.gz"
conf="$(mktemp)"; LOCKED=no; STOPPED=no

adm() { mongosh_router --eval "$JS_AUTH $1"; }
alert() { [ -x "$OPS_DIR/alert.sh" ] && "$OPS_DIR/alert.sh" CRITICAL "$(hostname): $1"; return 0; }
# Always give writes and the balancer back, however the script ends
cleanup() {
  local rc=$?
  if [ "$LOCKED" = yes ]; then
    adm 'const r = db.getSiblingDB("admin").fsyncUnlock(); if (!r.ok) quit(1);' >/dev/null ||
      { alert "CLUSTER MAY STILL BE WRITE LOCKED: run db.fsyncUnlock() on a mongos NOW"; warn "UNLOCK FAILED"; rc=1; }
  fi
  if [ "$STOPPED" = yes ]; then adm 'sh.startBalancer();' >/dev/null || { alert "Balancer was not restarted"; rc=1; }; fi
  rm -f "$conf" "$out.partial"
  [ "$rc" -eq 0 ] || { alert "MongoDB backup FAILED"; printf 'Backup failed\n' >&2; }
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

if [ "$BACKUP_MODE" = locked ]; then
  info "Stopping the balancer"
  on="$(adm 'print("B=" + sh.getBalancerState())' | sed -n 's/^.*B=//p')"
  [ "$on" = true ] && STOPPED=yes
  adm 'sh.stopBalancer();
       for (let i = 0; sh.isBalancerRunning().mode !== "off" || sh.isBalancerRunning().inBalancerRound; i++) { if (i > 600) quit(1); sleep(1000); }' >/dev/null
  info "Locking the cluster: writes are blocked until the dump finishes"
  LOCKED=yes
  adm 'const r = db.getSiblingDB("admin").fsyncLock(); if (!r.ok) { print(JSON.stringify(r)); quit(1); }' >/dev/null
fi

# The config file keeps the password out of the process list
echo "uri: \"mongodb://$MDB_USER:$MDB_PASSWORD@$(router_hosts)/?authSource=admin&tls=true&tlsCAFile=$TLS_DIR/ca.crt&readPreference=secondaryPreferred\"" > "$conf"
mongodump --config="$conf" --gzip --archive="$out.partial"
gzip -t "$out.partial"
mv "$out.partial" "$out"
(cd "$BACKUP_DIR" && sha256sum "$(basename "$out")" > "$out.sha256")
# Shard keys are needed to pre-shard collections before a restore
adm 'print(EJSON.stringify(db.getSiblingDB("config").collections.find().toArray()))' > "$out.shardkeys.json"
log "Created $out"
if [ -x "$OPS_DIR/post-backup.sh" ]; then "$OPS_DIR/post-backup.sh" "$out"
else warn "The backup exists only on this server. Add $OPS_DIR/post-backup.sh."; fi
find "$BACKUP_DIR" -maxdepth 1 -name "$CLUSTER_NAME-*.archive.gz*" -mtime "+${BACKUP_RETENTION_DAYS:-7}" -delete
