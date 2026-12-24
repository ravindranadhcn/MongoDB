# Shared helpers. Sourced by the other scripts. Works with bash 3.2 and later.
# shellcheck shell=bash
# shellcheck disable=SC2034

log()  { printf '\033[0;32m[ OK ]\033[0m %s\n' "$*"; }
info() { printf '[ .. ] %s\n' "$*"; }
warn() { printf '\033[0;33m[WARN]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[0;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }

KIT_DIR="${KIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
TLS_DIR="/etc/mongodb/tls"
OPS_DIR="/etc/mongodb-ops"

# Fills N_HOST N_IP N_ROLE N_SET, SHARD_SETS, CONFIG_SET from NODES.
load_config() {
  local f="${CLUSTER_ENV:-$KIT_DIR/config/cluster.env}" v h ip role set extra
  [ -r "$f" ] || die "Missing $f. Copy config/cluster.env.example to config/cluster.env and edit it."
  # shellcheck disable=SC1090
  . "$f"
  for v in CLUSTER_NAME NODES CONFIG_PORT SHARD_PORT MONGOS_PORT MONGO_SERIES MONGO_VERSION CERT_ORG APP_DB APP_USER; do
    [ -n "${!v:-}" ] || die "$v is empty in $f"
  done
  N_HOST=(); N_IP=(); N_ROLE=(); N_SET=(); SHARD_SETS=""; CONFIG_SET=""
  while read -r h ip role set extra; do
    case "$h" in ''|'#'*) continue ;; esac
    [ -n "$set" ] && [ -z "$extra" ] || die "NODES line needs exactly 4 fields: $h $ip $role $set"
    case "$role" in
      config) [ -z "$CONFIG_SET" ] || [ "$CONFIG_SET" = "$set" ] || die "Only one config replica set is allowed"
              CONFIG_SET="$set" ;;
      shard)  case " $SHARD_SETS " in *" $set "*) ;; *) SHARD_SETS="${SHARD_SETS:+$SHARD_SETS }$set" ;; esac ;;
      mongos) ;;
      *) die "Unknown role '$role' for $h" ;;
    esac
    N_HOST+=("$h"); N_IP+=("$ip"); N_ROLE+=("$role"); N_SET+=("$set")
  done <<<"$NODES"
  [ -n "$CONFIG_SET" ] && [ -n "$SHARD_SETS" ] || die "NODES needs config and shard servers"
}

role_port() { case "$1" in config) echo "$CONFIG_PORT" ;; shard) echo "$SHARD_PORT" ;; mongos) echo "$MONGOS_PORT" ;; esac; }

# set_hosts <replica-set> -> host:port,host:port,host:port
set_hosts() {
  local i out=""
  for i in "${!N_HOST[@]}"; do
    [ "${N_SET[$i]}" = "$1" ] && out="${out:+$out,}${N_HOST[$i]}:$(role_port "${N_ROLE[$i]}")"
  done
  echo "$out"
}
router_hosts() {
  local i out=""
  for i in "${!N_HOST[@]}"; do
    [ "${N_ROLE[$i]}" = mongos ] && out="${out:+$out,}${N_HOST[$i]}:$MONGOS_PORT"
  done
  echo "$out"
}
# first_of <role|replica-set> -> hostname of its first server
first_of() {
  local i
  for i in "${!N_HOST[@]}"; do
    if [ "${N_ROLE[$i]}" = "$1" ] || [ "${N_SET[$i]}" = "$1" ]; then echo "${N_HOST[$i]}"; return 0; fi
  done
}

# Stops on layouts that are not highly available.
check_topology() {
  local s n i
  for s in $CONFIG_SET $SHARD_SETS; do
    n=0; for i in "${!N_HOST[@]}"; do [ "${N_SET[$i]}" = "$s" ] && n=$((n + 1)); done
    [ "$n" -eq 3 ] || die "Replica set $s has $n members; this kit needs 3"
  done
  n=0; for i in "${!N_HOST[@]}"; do [ "${N_ROLE[$i]}" = mongos ] && n=$((n + 1)); done
  [ "$n" -ge 2 ] || die "At least 2 mongos routers are needed for high availability"
  [ "$(printf '%s\n' "${N_HOST[@]}" | sort | uniq -d | wc -l)" -eq 0 ] || die "A hostname is listed twice"
  [ "$(printf '%s\n' "${N_IP[@]}" | sort | uniq -d | wc -l)" -eq 0 ] || die "An IP address is listed twice"
}

require_root() { [ "$(id -u)" -eq 0 ] || die "Run as root: sudo $0 $*"; }

detect_os() {
  [ -r /etc/os-release ] || die "No /etc/os-release: this is not Red Hat Enterprise Linux."
  # shellcheck disable=SC1091
  . /etc/os-release
  case "$ID" in
    rhel|rocky|almalinux|ol|centos) ;;
    *) die "These scripts are for Red Hat family systems. This is $PRETTY_NAME: use the ubuntu folder." ;;
  esac
  OS_MAJOR="${VERSION_ID%%.*}"; OS_NAME="$PRETTY_NAME"
  case "$OS_MAJOR" in 8|9|10) ;; *) die "Unsupported $PRETTY_NAME (need release 8, 9 or 10)" ;; esac
  DB_PATH=/var/lib/mongo; MONGO_USER=mongod; LOG_DIR=/var/log/mongodb
}

# Sets NODE_HOST NODE_IP ROLE SET PORT SERVICE for this machine.
detect_node() {
  local i addrs
  addrs="$(ip -o addr show | awk '{sub(/\/.*/,"",$4); print $4}')"
  for i in "${!N_IP[@]}"; do
    if grep -qxF "${N_IP[$i]}" <<<"$addrs"; then
      NODE_HOST="${N_HOST[$i]}"; NODE_IP="${N_IP[$i]}"; ROLE="${N_ROLE[$i]}"; SET="${N_SET[$i]}"
      PORT="$(role_port "$ROLE")"; SERVICE=mongod; [ "$ROLE" = mongos ] && SERVICE=mongos
      return 0
    fi
  done
  die "None of this machine's IP addresses is listed in NODES"
}

# msh <connection-string> [mongosh args]. Passwords go through the environment.
msh() { local uri="$1"; shift; mongosh "$uri" --tls --tlsCAFile "$TLS_DIR/ca.crt" --quiet --norc "$@"; }
# This server only
mongosh_local() { msh "mongodb://127.0.0.1:$PORT/admin?directConnection=true&serverSelectionTimeoutMS=5000" "$@"; }
# A replica set, following its primary
mongosh_set() { local s="$1"; shift; msh "mongodb://$(set_hosts "$s")/admin?replicaSet=$s&serverSelectionTimeoutMS=15000" "$@"; }
# The cluster, through any router
mongosh_router() { msh "mongodb://$(router_hosts)/admin?serverSelectionTimeoutMS=15000" "$@"; }

# load_creds admin|monitor|backup|app [VARNAME-prefix]
load_creds() {
  local f="$OPS_DIR/$1.env"
  [ -r "$f" ] || f="$KIT_DIR/secrets/$1.env"   # before 09-install-ops.sh has run
  [ -r "$f" ] || die "Missing $1.env (copy it from the admin machine's secrets folder)"
  # shellcheck disable=SC1090
  . "$f"
  export MDB_USER MDB_PASSWORD
}
# shellcheck disable=SC2016
JS_AUTH='db.getSiblingDB("admin").auth(process.env.MDB_USER, process.env.MDB_PASSWORD);'
