# Shared helpers. Sourced by the other scripts; not run directly.
# shellcheck shell=bash
# shellcheck disable=SC2034  # variables here are used by the sourcing scripts

log()  { printf '\033[0;32m[ OK ]\033[0m %s\n' "$*"; }
info() { printf '[ .. ] %s\n' "$*"; }
warn() { printf '\033[0;33m[WARN]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[0;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }

KIT_DIR="${KIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
TLS_DIR="/etc/mongodb/tls"
OPS_DIR="/etc/mongodb-ops"

load_config() {
  local f="${CLUSTER_ENV:-$KIT_DIR/config/cluster.env}" v
  [ -r "$f" ] || die "Missing $f. Copy config/cluster.env.example to config/cluster.env and edit it."
  # shellcheck disable=SC1090
  . "$f"
  for v in REPLSET MONGO_PORT NODE1_HOST NODE1_IP NODE2_HOST NODE2_IP NODE3_HOST NODE3_IP \
           MONGO_SERIES MONGO_VERSION CERT_ORG APP_DB APP_USER; do
    [ -n "${!v:-}" ] || die "$v is empty in $f"
  done
  NODE_HOSTS=("$NODE1_HOST" "$NODE2_HOST" "$NODE3_HOST")
  NODE_IPS=("$NODE1_IP" "$NODE2_IP" "$NODE3_IP")
  SEEDS="$NODE1_HOST:$MONGO_PORT,$NODE2_HOST:$MONGO_PORT,$NODE3_HOST:$MONGO_PORT"
}

require_root() { [ "$(id -u)" -eq 0 ] || die "Run as root: sudo $0 $*"; }

# Sets OS_FAMILY, DB_PATH, LOG_DIR, MONGO_USER from /etc/os-release.
detect_os() {
  [ -r /etc/os-release ] || die "Not a supported Linux system (no /etc/os-release)."
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_MAJOR="${VERSION_ID%%.*}"
  OS_CODENAME="${VERSION_CODENAME:-}"
  OS_NAME="$PRETTY_NAME"
  case "$ID" in
    ubuntu)
      case "$VERSION_ID" in 22.04|24.04|26.04) ;; *) die "Unsupported Ubuntu $VERSION_ID (need 22.04, 24.04 or 26.04)";; esac
      OS_FAMILY=debian; DB_PATH=/var/lib/mongodb; MONGO_USER=mongodb ;;
    rhel|rocky|almalinux|ol|centos)
      case "$OS_MAJOR" in 8|9|10) ;; *) die "Unsupported $PRETTY_NAME (need release 8, 9 or 10)";; esac
      OS_FAMILY=rhel; DB_PATH=/var/lib/mongo; MONGO_USER=mongod ;;
    *) die "Unsupported OS: $PRETTY_NAME" ;;
  esac
  LOG_DIR=/var/log/mongodb
}

# Sets NODE_NUM, NODE_HOST, NODE_IP by matching this machine's IP addresses.
detect_node() {
  local i addrs
  addrs="$(ip -o addr show | awk '{sub(/\/.*/,"",$4); print $4}')"
  for i in 0 1 2; do
    if grep -qxF "${NODE_IPS[$i]}" <<<"$addrs"; then
      NODE_NUM=$((i + 1)); NODE_HOST="${NODE_HOSTS[$i]}"; NODE_IP="${NODE_IPS[$i]}"
      return 0
    fi
  done
  die "None of this machine's IPs match NODE1_IP, NODE2_IP or NODE3_IP in cluster.env"
}

# mongosh against this node only. Passwords go through the environment, never argv.
mongosh_local() {
  mongosh "mongodb://127.0.0.1:$MONGO_PORT/admin?directConnection=true&serverSelectionTimeoutMS=5000" \
    --tls --tlsCAFile "$TLS_DIR/ca.crt" --quiet --norc "$@"
}

# mongosh against the replica set (follows the primary).
mongosh_rs() {
  mongosh "mongodb://$SEEDS/admin?replicaSet=$REPLSET&serverSelectionTimeoutMS=15000" \
    --tls --tlsCAFile "$TLS_DIR/ca.crt" --quiet --norc "$@"
}

# load_creds monitor|admin|backup|app  -> exports MDB_USER, MDB_PASSWORD
load_creds() {
  local f="$OPS_DIR/$1.env"
  [ -r "$f" ] || die "Missing $f (created by 07-init-replica-set.sh; copy it from node 1)"
  # shellcheck disable=SC1090
  . "$f"
  export MDB_USER MDB_PASSWORD
}

# Prefix for mongosh --eval scripts: authenticates from the environment.
# shellcheck disable=SC2016
JS_AUTH='db.getSiblingDB("admin").auth(process.env.MDB_USER, process.env.MDB_PASSWORD);'
