#!/usr/bin/env bash
# Any pbm command: pbm.sh <replica-set|sharded|converted> status | list | logs | backup
set -euo pipefail
. "$(dirname "$0")/env.sh" "${1:-}"
shift
confirm_context
pbm "$@"
