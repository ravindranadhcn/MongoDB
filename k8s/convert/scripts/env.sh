# Settings for converting the replica set in namespace "mongodb" in place.
NS=mongodb
SHARDS=shard2
OU=rs-prod-members
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CERT_DIR="$_here/../../certs"          # the replica set kit's CA and certificates
. "$_here/../../sharded/scripts/lib.sh"
CONVERT_DIR="$_here/.."
# True once rs-prod runs with the shard setting
is_converted() {
  local cm
  cm="$(kc get statefulset mongodb -o 'jsonpath={.spec.template.spec.volumes[?(@.name=="config")].configMap.name}')" || return 1
  kc get configmap "$cm" -o yaml | grep -q shardsvr
}
