#!/usr/bin/env bash
# Makes rs-prod the first shard: rolling restart (brief write pauses), then addShard.
# Point of no return: there is no documented way back after addShard.
set -euo pipefail
. "$(dirname "$0")/env.sh"
confirm_context
no_sidecar
kc rollout status statefulset/mongodb --timeout=60s >/dev/null || die "The replica set is not healthy"
router_js 'quit(0)' >/dev/null || die "mongos is not reachable. Run 01-add-servers.sh first."
echo "Take and test a backup before this step."
read -rp "Type 'convert' to continue: " a; [ "$a" = convert ] || die "Cancelled"
kubectl apply -k "$CONVERT_DIR/stage2-shardsvr"
wait_ready mongodb
role="$(run_js mongodb-0 "$(local_uri rs-prod)" "$AUTH"' print(db.adminCommand({ getCmdLineOpts: 1 }).parsed.sharding.clusterRole)' "ADMIN_PW=$(secret ADMIN_PASSWORD)")"
[ "$role" = shardsvr ] || die "mongodb-0 does not run with clusterRole shardsvr (got '$role')"
add_shard rs-prod
router_js 'sh.stopBalancer();' >/dev/null || die "Could not stop the balancer"
log "rs-prod is shard 1. Now move every application to mongos.$NS.svc.cluster.local:27017"
echo "Then run 03-add-second-shard.sh"
