#!/usr/bin/env bash
# Checks members, majority writes, authentication and TLS.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
confirm_context
not_converted
ADMIN_PW="$(secret ADMIN_PASSWORD)"
FAILS=0
check() { # description command...
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then log "$d"; else printf '\033[0;31m[FAIL]\033[0m %s\n' "$d"; FAILS=$((FAILS + 1)); fi
}
admin_js() { mongo_exec mongodb-0 "$rs_uri" "$JS_AUTH $1" "ADMIN_PW=$ADMIN_PW"; }
no_tls() { ! kc exec mongodb-0 -c mongod -- mongosh "mongodb://127.0.0.1:27017/?directConnection=true&serverSelectionTimeoutMS=3000" --quiet --norc --eval 'db.hello()'; }
no_auth() { ! mongo_exec mongodb-0 "$local_uri" 'db.adminCommand({ listDatabases: 1 }).databases.length'; }

check "One primary and two secondaries" admin_js 'if (rs.status().members.map(m => m.stateStr).sort().join() !== "PRIMARY,SECONDARY,SECONDARY") quit(1);'
check "Write acknowledged by all three members" admin_js '
  const d = db.getSiblingDB("kit_verify");
  d.t.insertOne({ at: new Date() }, { writeConcern: { w: 3, wtimeout: 15000 } });
  d.dropDatabase();'
check "Connections without TLS are refused" no_tls
check "Unauthenticated commands are refused" no_auth
check "Pods are on three different worker nodes" test "$(kc get pods -l app=mongodb -o 'jsonpath={range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | grep -c .)" -eq 3
[ "$FAILS" -eq 0 ] || die "$FAILS check(s) failed"
log "Cluster verified"
