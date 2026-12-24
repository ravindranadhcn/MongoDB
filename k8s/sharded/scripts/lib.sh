# Shared helpers for the sharded cluster (also used by ../convert). bash 3.2+.
# shellcheck shell=bash
# shellcheck disable=SC2034,SC2016
NS="${NS:-mongodb-sharded}"
SHARDS="${SHARDS:-shard1 shard2}"
CERT_DIR="${CERT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/certs}"
OU="${OU:-mdb-sharded-members}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TLSO="--tls --tlsCAFile /etc/mongodb/tls/ca.crt --quiet --norc"

log()  { printf '\033[0;32m[ OK ]\033[0m %s\n' "$*"; }
info() { printf '[ .. ] %s\n' "$*"; }
die()  { printf '\033[0;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }
kc()   { kubectl --namespace "$NS" "$@"; }

confirm_context() {
  local ctx a
  ctx="$(kubectl config current-context 2>/dev/null)" || die "kubectl has no current context"
  [ "${KUBE_CONTEXT:-}" = "$ctx" ] && return 0
  echo "Kubernetes context: $ctx"
  read -rp "Type the context name to continue: " a
  [ "$a" = "$ctx" ] || die "Cancelled"
}

# A "set" is cfg, shardN, mongos, or rs-prod (the converted replica set)
pod_name() { case "$1" in rs-prod) echo "mongodb-$2" ;; *) echo "$1-$2" ;; esac; }
set_svc()  { case "$1" in rs-prod) echo mongodb-svc ;; mongos) echo mongos-svc ;; *) echo "$1" ;; esac; }
set_port() { case "$1" in cfg) echo 27019 ;; rs-prod|mongos) echo 27017 ;; *) echo 27018 ;; esac; }
set_size() { case "$1" in mongos) echo 2 ;; *) echo 3 ;; esac; }
pod_dns()  { echo "$(pod_name "$1" "$2").$(set_svc "$1").$NS.svc.cluster.local"; }
set_hosts() {
  local i out=""
  for ((i = 0; i < $(set_size "$1"); i++)); do out="${out:+$out,}$(pod_dns "$1" "$i"):$(set_port "$1")"; done
  echo "$out"
}
local_uri() { echo "mongodb://127.0.0.1:$(set_port "$1")/admin?directConnection=true"; }
set_uri()   { echo "mongodb://$(set_hosts "$1")/admin?replicaSet=$1"; }

secret() { kc get secret mongodb-users -o "jsonpath={.data.$1}" | base64 --decode; }

# run_js <pod> <uri> <javascript> [NAME=value ...]
# Values reach mongosh as environment variables over stdin, so passwords never
# appear in a process list or in the API audit log.
run_js() {
  local pod="$1" uri="$2" js="$3" c=mongod; shift 3
  case "$pod" in mongos-*) c=mongos ;; esac
  { [ $# -eq 0 ] || printf '%s\n' "$@"; echo; } | kc exec -i "$pod" -c "$c" -- bash -c \
    'while IFS= read -r l && [ -n "$l" ]; do export "$l"; done
     exec mongosh "$1" --tls --tlsCAFile /etc/mongodb/tls/ca.crt --quiet --norc --eval "$2"' _ "$uri" "$js"
}
AUTH='db.getSiblingDB("admin").auth("admin", process.env.ADMIN_PW);'

# --- certificates -------------------------------------------------------------
ca_prompt() { # sets CA_PASSPHRASE; $1 = CA key path
  if [ -z "${CA_PASSPHRASE:-}" ]; then
    read -rsp "CA key passphrase (12+ characters): " CA_PASSPHRASE; echo
    if [ ! -f "$1" ]; then
      local again; read -rsp "Repeat passphrase: " again; echo
      [ "$CA_PASSPHRASE" = "$again" ] || die "Passphrases do not match"
    fi
  fi
  [ "${#CA_PASSPHRASE}" -ge 12 ] || die "Passphrase must have at least 12 characters"
  export CA_PASSPHRASE
}
# gen_cert <set> <ordinal> <organisation> [extra SAN ...]  (needs TMP and CA_PASSPHRASE)
gen_cert() {
  local set="$1" i="$2" org="$3" pod dns san pem x; shift 3
  pod="$(pod_name "$set" "$i")"; dns="$(pod_dns "$set" "$i")"; pem="$CERT_DIR/$pod.pem"
  if [ -f "$pem" ] && [ "${RENEW:-no}" = no ]; then log "Exists: $pod.pem"; return 0; fi
  san="DNS:$dns,DNS:localhost,IP:127.0.0.1"
  for x in "$@"; do san="$san,DNS:$x"; done
  printf '[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nO=%s\nOU=%s\nCN=%s\n[v3]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment,keyAgreement\nextendedKeyUsage=serverAuth,clientAuth\nsubjectAltName=%s\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n' \
    "$org" "$OU" "$pod" "$san" > "$TMP/n.cnf"
  openssl genrsa -out "$TMP/n.key" 3072 2>/dev/null
  openssl req -new -sha256 -key "$TMP/n.key" -config "$TMP/n.cnf" -out "$TMP/n.csr"
  # </dev/null: OpenSSL 4 cannot read the passphrase when stdin is a socket
  openssl x509 -req -sha256 -days 825 -in "$TMP/n.csr" -CA "$CERT_DIR/ca.crt" -CAkey "$CERT_DIR/ca-private/ca.key" \
    -passin env:CA_PASSPHRASE -set_serial "0x$(openssl rand -hex 16)" -extfile "$TMP/n.cnf" -extensions v3 \
    -out "$TMP/n.crt" 2>"$TMP/err" </dev/null || { cat "$TMP/err" >&2; die "Signing failed for $pod"; }
  cat "$TMP/n.crt" "$TMP/n.key" > "$pem.new"
  openssl verify -CAfile "$CERT_DIR/ca.crt" "$pem.new" >/dev/null || die "Verification failed for $pod"
  mv "$pem.new" "$pem"; log "Created $pod.pem"
}
all_certs() { # <organisation> <sets...>
  local org="$1" s i; shift
  for s in "$@"; do
    for ((i = 0; i < $(set_size "$s"); i++)); do
      if [ "$s" = mongos ]; then gen_cert "$s" "$i" "$org" "mongos.$NS.svc.cluster.local"
      else gen_cert "$s" "$i" "$org"; fi
    done
  done
}
# Every *.pem in CERT_DIR plus the CA goes into one secret
tls_secret() {
  local f args=(--from-file="$CERT_DIR/ca.crt")
  for f in "$CERT_DIR"/*.pem; do args+=(--from-file="$f"); done
  kc create secret generic mongodb-tls "${args[@]}" --dry-run=client -o yaml | kc apply -f - >/dev/null
  log "Secret mongodb-tls"
}

# --- cluster steps ------------------------------------------------------------
wait_ready() { local s; for s in "$@"; do info "Waiting for $s"; kc rollout status "statefulset/$s" --timeout=20m >/dev/null || die "$s is not ready: kubectl -n $NS describe pods"; done; }

init_set() { # <cfg|shardN>: initiate; shards also get shard-local users
  local s="$1" first state="" role=shard _
  first="$(pod_name "$s" 0)"; [ "$s" = cfg ] && role=config
  run_js "$first" "$(local_uri "$s")" '
    const env = process.env;
    if (db.hello().setName) print("Already initiated");
    else {
      const cfg = { _id: env.SET, members: env.HOSTS.split(",").map((host, i) => ({ _id: i, host, priority: env.ROLE === "shard" && i === 0 ? 2 : 1 })) };
      if (env.ROLE === "config") cfg.configsvr = true;
      const r = rs.initiate(cfg);
      if (!r.ok) { print(JSON.stringify(r)); quit(1); }
    }' "SET=$s" "ROLE=$role" "HOSTS=$(set_hosts "$s")" || die "rs.initiate failed for $s"
  for _ in $(seq 1 60); do
    state="$(run_js "$first" "$(local_uri "$s")" 'const h = db.hello(); print((process.env.ROLE === "config" ? h.primary : h.isWritablePrimary) ? "primary" : "waiting")' "ROLE=$role" 2>/dev/null || true)"
    [ "$state" = primary ] && break
    sleep 3
  done
  [ "$state" = primary ] || die "$s has no usable primary. Check the pod logs and run again."
  if [ "$role" = shard ]; then
    run_js "$first" "$(local_uri "$s")" '
      const env = process.env, admin = db.getSiblingDB("admin");
      const login = () => { try { return admin.auth("admin", env.ADMIN_PW).ok === 1; } catch (e) { return false; } };
      if (!login()) { admin.createUser({ user: "admin", pwd: env.ADMIN_PW, roles: ["root"] }); if (!login()) quit(1); }
      if (!admin.getUser("monitor")) admin.createUser({ user: "monitor", pwd: env.MONITOR_PW, roles: ["clusterMonitor", { role: "read", db: "local" }] });
      const c = rs.conf();
      if (c.members.some(m => m.priority !== 1)) { c.members.forEach(m => m.priority = 1); rs.reconfig(c); }' \
      "ADMIN_PW=$(secret ADMIN_PASSWORD)" "MONITOR_PW=$(secret MONITOR_PASSWORD)" || die "User setup failed on $s"
  fi
  log "Replica set $s"
}

cluster_users() { # created through a router, stored on the config servers
  run_js mongos-0 "$(local_uri mongos)" '
    const env = process.env, admin = db.getSiblingDB("admin");
    const login = () => { try { return admin.auth("admin", env.ADMIN_PW).ok === 1; } catch (e) { return false; } };
    if (!login()) { admin.createUser({ user: "admin", pwd: env.ADMIN_PW, roles: ["root"] }); if (!login()) quit(1); }
    const ensure = (d, user, pwd, roles) => {
      const t = db.getSiblingDB(d);
      if (t.getUser(user)) t.updateUser(user, { pwd, roles }); else t.createUser({ user, pwd, roles });
      print("User ready: " + d + "." + user);
    };
    ensure("admin", "monitor", env.MONITOR_PW, ["clusterMonitor", { role: "read", db: "local" }]);
    ensure("admin", "backup", env.BACKUP_PW, ["backup", "clusterManager", "hostManager"]);
    ensure(env.APP_DB, env.APP_USER, env.APP_PW, [{ role: "readWrite", db: env.APP_DB }]);' \
    "ADMIN_PW=$(secret ADMIN_PASSWORD)" "MONITOR_PW=$(secret MONITOR_PASSWORD)" "BACKUP_PW=$(secret BACKUP_PASSWORD)" \
    "APP_PW=$(secret APP_PASSWORD)" "APP_USER=$(secret APP_USER)" "APP_DB=$(secret APP_DB)" || die "User creation failed"
}

router_js() { run_js mongos-0 "$(local_uri mongos)" "$AUTH $1" "ADMIN_PW=$(secret ADMIN_PASSWORD)" "${@:2}"; }

add_shard() {
  router_js '
    if (db.adminCommand({ listShards: 1 }).shards.some(s => s._id === process.env.SHARD)) print("Already added");
    else { const r = sh.addShard(process.env.SEED); if (!r.ok) { print(JSON.stringify(r)); quit(1); } }' \
    "SHARD=$1" "SEED=$1/$(set_hosts "$1")" || die "Could not add shard $1"
  log "Shard $1"
}
balancer_window() {
  router_js 'db.getSiblingDB("config").settings.updateOne({ _id: "balancer" }, { $set: { activeWindow: { start: process.env.BSTART, stop: process.env.BSTOP } } }, { upsert: true });' \
    "BSTART=${BALANCER_START:-01:00}" "BSTOP=${BALANCER_STOP:-05:00}" >/dev/null || die "Could not set the balancer window"
  log "Balancer window ${BALANCER_START:-01:00} to ${BALANCER_STOP:-05:00} UTC"
}
# Refuse to overwrite a pbm-agent sidecar added by ../backup
no_sidecar() {
  ! kc get statefulset cfg -o 'jsonpath={.spec.template.spec.containers[*].name}' 2>/dev/null | grep -qw pbm-agent ||
    die "Continuous backup is enabled. Deploy with ../backup/scripts/enable.sh, or this would remove it."
}
