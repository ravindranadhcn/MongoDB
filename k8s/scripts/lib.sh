# Shared helpers. Sourced by the other scripts. Works with macOS bash 3.2.
# shellcheck shell=bash
NS=mongodb
RS=rs-prod
DOMAIN="mongodb-svc.$NS.svc.cluster.local"
SEEDS="mongodb-0.$DOMAIN:27017,mongodb-1.$DOMAIN:27017,mongodb-2.$DOMAIN:27017"
K8S_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log()  { printf '\033[0;32m[ OK ]\033[0m %s\n' "$*"; }
info() { printf '[ .. ] %s\n' "$*"; }
die()  { printf '\033[0;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }
kc()   { kubectl --namespace "$NS" "$@"; }

# Shows which cluster is about to be used and asks before going on.
# Skip the question with KUBE_CONTEXT=<exact context name>.
confirm_context() {
  local ctx a
  ctx="$(kubectl config current-context 2>/dev/null)" || die "kubectl has no current context"
  [ "${KUBE_CONTEXT:-}" = "$ctx" ] && return 0
  echo "Kubernetes context: $ctx"
  read -rp "Type the context name to continue: " a
  [ "$a" = "$ctx" ] || die "Cancelled"
}

# The plain replica set scripts must not undo a conversion or a backup sidecar
not_converted() {
  ! kc get statefulset cfg >/dev/null 2>&1 || die "This replica set is now a shard. Use the convert/ and sharded/ scripts."
}
no_sidecar() {
  ! kc get statefulset mongodb -o 'jsonpath={.spec.template.spec.containers[*].name}' 2>/dev/null | grep -qw pbm-agent ||
    die "Continuous backup is enabled. Deploy with backup/scripts/enable.sh, or this would remove it."
}

secret() { kc get secret mongodb-users -o "jsonpath={.data.$1}" | base64 --decode; }

# mongo_exec <pod> <uri> <javascript> [NAME=value ...]
# The NAME=value pairs reach mongosh as environment variables. They are sent on
# stdin, so passwords never appear in a process list or in the audit log.
mongo_exec() {
  local pod="$1" uri="$2" js="$3"; shift 3
  { [ $# -eq 0 ] || printf '%s\n' "$@"; echo; } | kc exec -i "$pod" -c mongod -- bash -c \
    'while IFS= read -r l && [ -n "$l" ]; do export "$l"; done
     exec mongosh "$1" --tls --tlsCAFile /etc/mongodb/tls/ca.crt --quiet --norc --eval "$2"' _ "$uri" "$js"
}
local_uri="mongodb://127.0.0.1:27017/admin?directConnection=true"
rs_uri="mongodb://$SEEDS/admin?replicaSet=$RS"
JS_AUTH='db.getSiblingDB("admin").auth("admin", process.env.ADMIN_PW);'
