#!/usr/bin/env bash
# Cluster users, shards and balancer window. Safe to run again; also adds a new shard.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
confirm_context
cluster_users
for s in $SHARDS; do add_shard "$s"; done
balancer_window
echo "Applications connect to mongos.$NS.svc.cluster.local:27017 (no replicaSet option)."
