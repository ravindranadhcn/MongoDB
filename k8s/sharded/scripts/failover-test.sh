#!/usr/bin/env bash
# Deletes the primary pod of one set and times the recovery.  failover-test.sh cfg|shard1|shard2
set -euo pipefail
. "$(dirname "$0")/lib.sh"
s="${1:-}"
case " cfg $SHARDS " in *" $s "*) [ -n "$s" ] || die "Usage: $0 <set>" ;; *) die "Usage: $0 <one of: cfg $SHARDS>" ;; esac
confirm_context
ADMIN_PW="$(secret ADMIN_PASSWORD)"
kc rollout status "statefulset/$s" --timeout=30s >/dev/null || die "Not all pods of $s are ready. Not testing now."
primary_of() { run_js "$1" "$(set_uri "$s")" 'print(db.hello().primary.split(".")[0])' 2>/dev/null || true; }
old="$(primary_of "$s-0")"; [ -n "$old" ] || die "No primary found"
other="$s-0"; [ "$old" = "$s-0" ] && other="$s-1"
read -rp "Delete primary pod $old? Type 'failover': " a; [ "$a" = failover ] || die "Cancelled"
t0=$(date +%s); kc delete pod "$old" --wait=false >/dev/null
new=""
for _ in $(seq 1 60); do new="$(primary_of "$other")"; [ -n "$new" ] && [ "$new" != "$old" ] && break; sleep 2; done
[ -n "$new" ] && [ "$new" != "$old" ] || die "No new primary after 2 minutes"
log "$s: $old -> $new in about $(($(date +%s) - t0))s"
wait_ready "$s"
