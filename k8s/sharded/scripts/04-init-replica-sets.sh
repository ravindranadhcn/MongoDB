#!/usr/bin/env bash
# Initiates the config set, then each shard. Safe to run again before step 05.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
confirm_context
init_set cfg
for s in $SHARDS; do init_set "$s"; done
wait_ready mongos
