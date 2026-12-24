#!/usr/bin/env bash
# Run only after EVERY application connects through mongos.
set -euo pipefail
. "$(dirname "$0")/env.sh"
confirm_context
found="$(run_js mongodb-0 "$(set_uri rs-prod)" "$AUTH"'
  db.getSiblingDB("admin").aggregate([
    { $currentOp: { allUsers: true, idleConnections: true } },
    { $match: { "effectiveUsers.user": process.env.APP_USER, runBy: { $exists: false } } },
    { $group: { _id: "$client", n: { $sum: 1 } } }
  ]).forEach(c => print("CLIENT " + c._id + " " + c.n));' "ADMIN_PW=$(secret ADMIN_PASSWORD)" "APP_USER=$(secret APP_USER)")"
if grep -q '^CLIENT' <<<"$found"; then
  echo "$found"
  die "Application connections still go to rs-prod directly. Move them to mongos first."
fi
log "No direct application connections seen right now"
read -rp "Have ALL applications and jobs used mongos for a full business cycle? Type 'yes': " a
[ "$a" = yes ] || die "Cancelled"
add_shard shard2
balancer_window
router_js 'sh.startBalancer();' >/dev/null || die "Could not start the balancer"
log "Two shards. Choose shard keys, then shard collections (see docs/CONVERT_TO_SHARDED.md)."
