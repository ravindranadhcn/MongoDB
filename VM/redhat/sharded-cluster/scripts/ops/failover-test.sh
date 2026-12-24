#!/usr/bin/env bash
# Steps down the primary of one replica set and times the recovery. Run on a
# router, in an agreed window.   sudo failover-test.sh <config-or-shard-set-name>
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
[ -r "$OPS_DIR/cluster.env" ] && CLUSTER_ENV="$OPS_DIR/cluster.env"
load_config; require_root; load_creds admin
s="${1:-}"; case " $CONFIG_SET $SHARD_SETS " in *" $s "*) [ -n "$s" ] || die "Usage: $0 <set>" ;; *) die "Usage: $0 <one of: $CONFIG_SET $SHARD_SETS>" ;; esac
primary() { mongosh_set "$s" --eval 'print("P=" + db.hello().primary)' 2>/dev/null | sed -n 's/^.*P=//p'; }
old="$(primary)"; [ -n "$old" ] || die "No primary in $s"
n="$(mongosh_set "$s" --eval "$JS_AUTH"' print("N=" + rs.status().members.filter(m => m.health === 1).length)' | sed -n 's/^.*N=//p')"
[ "$n" = 3 ] || die "Only ${n:-0} of 3 members are healthy. Not testing now."
echo "Set $s, primary $old."
read -rp "Type 'failover' to continue: " a; [ "$a" = failover ] || die "Cancelled"
msh "mongodb://$old/admin?directConnection=true" --eval "$JS_AUTH"' db.adminCommand({ replSetStepDown: 60, secondaryCatchUpPeriodSecs: 10 })' >/dev/null || die "Step down was refused"
t0=$(date +%s); new=""
for _ in $(seq 1 60); do new="$(primary)"; [ -n "$new" ] && [ "$new" != "$old" ] && break; sleep 1; done
[ -n "$new" ] && [ "$new" != "$old" ] || die "No new primary after 60s"
log "Failover of $s: $old -> $new in about $(($(date +%s) - t0))s"
