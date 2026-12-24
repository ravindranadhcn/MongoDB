# usage: . env.sh <replica-set|sharded|converted>
MODE="${1:-}"
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$MODE" in
  replica-set) NS=mongodb;         SHARDS=rs-prod;          PBM_SETS=rs-prod;               CTL=rs-prod ;;
  sharded)     NS=mongodb-sharded; SHARDS="shard1 shard2";  PBM_SETS="cfg shard1 shard2";   CTL=cfg ;;
  converted)   NS=mongodb;         SHARDS="rs-prod shard2"; PBM_SETS="cfg rs-prod shard2";  CTL=cfg ;;
  *) echo "First argument: replica-set, sharded or converted" >&2; exit 1 ;;
esac
. "$_here/../../sharded/scripts/lib.sh"
BACKUP_DIR="$_here/.."
# pod that runs the pbm command-line tool
CTL_POD="$(pod_name "$CTL" 0)"
# pbm <arguments>: run the PBM tool in the sidecar, connected to the control set
pbm() {
  kc exec "$CTL_POD" -c pbm-agent -- sh -c \
    'export PBM_MONGODB_URI="mongodb://pbm:$PBM_PASSWORD@$1/?authSource=admin&replicaSet=$2&tls=true&tlsCAFile=/etc/mongodb/tls/ca.crt"; shift 2; exec pbm "$@"' \
    _ "$(set_hosts "$CTL")" "$CTL" "$@"
}
