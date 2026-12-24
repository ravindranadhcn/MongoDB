#!/usr/bin/env bash
# Restore from a backup made by backup.sh, through a router.
#   restore.sh <archive> --ns 'appdb.*' --to 'appdb_check.*'   next to live data (safe)
#   restore.sh <archive> --ns 'appdb.orders'                   into an EMPTY or new namespace
# Existing collections are never dropped here: --drop would remove sharding.
# Shard the target collection first if it should be sharded (see *.shardkeys.json).
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root; load_creds admin
usage() { sed -n '2,7p' "$0" | sed 's/^# //'; exit 1; }
[ $# -ge 3 ] || usage
archive="$1"; shift; NS=""; TO=""
while [ $# -gt 0 ]; do
  case "$1" in --ns) NS="${2:?}"; shift 2 ;; --to) TO="${2:?}"; shift 2 ;; *) usage ;; esac
done
[ -n "$NS" ] || usage
[ -r "$archive" ] || die "Cannot read $archive"
(cd "$(dirname "$archive")" && sha256sum -c --quiet "$(basename "$archive").sha256") || die "Checksum missing or wrong"
args=(--gzip --archive="$archive" --nsInclude="$NS" --writeConcern='{w:"majority"}' --stopOnError)
[ -n "$TO" ] && args+=(--nsFrom="$NS" --nsTo="$TO")
echo "Restore $NS${TO:+ into $TO}"
read -rp "Type the cluster name ($CLUSTER_NAME) to continue: " a; [ "$a" = "$CLUSTER_NAME" ] || die "Cancelled"
umask 077; conf="$(mktemp)"; trap 'rm -f "$conf"' EXIT
echo "uri: \"mongodb://$MDB_USER:$MDB_PASSWORD@$(router_hosts)/?authSource=admin&tls=true&tlsCAFile=$TLS_DIR/ca.crt\"" > "$conf"
mongorestore --config="$conf" "${args[@]}"
log "Restore finished"
