#!/usr/bin/env bash
# Point-in-time restore. DROPS all user databases on the target before loading.
#   restore.sh <mode> start 2026-12-23T14:27:00     (UTC, inside a range from "pbm list")
#   restore.sh <mode> finish                        after "pbm status" shows it is done
# Stop your applications before "start".
set -euo pipefail
. "$(dirname "$0")/env.sh" "${1:-}"
action="${2:-}"; when="${3:-}"
confirm_context
case "$action" in
  start)
    [[ "$when" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] || die "Give the time as YYYY-MM-DDTHH:MM:SS"
    pbm list
    echo "This DROPS all user databases in namespace $NS and restores them as of $when UTC."
    read -rp "Applications stopped? Type the namespace to continue: " a; [ "$a" = "$NS" ] || die "Cancelled"
    pbm config --set pitr.enabled=false
    if [ "$MODE" != replica-set ]; then
      router_js 'sh.stopBalancer();' >/dev/null || die "Could not stop the balancer"
      kc scale statefulset mongos --replicas=0 >/dev/null
      kc wait --for=delete pod/mongos-0 pod/mongos-1 --timeout=3m >/dev/null 2>&1 || true
      log "Routers stopped"
    fi
    pbm restore --time="$when" --yes
    echo "Watch: pbm.sh $MODE status. When the restore has finished, run: restore.sh $MODE finish" ;;
  finish)
    pbm status
    read -rp "Has the restore finished successfully? Type 'yes': " a; [ "$a" = yes ] || die "Cancelled"
    if [ "$MODE" != replica-set ]; then
      kc scale statefulset mongos --replicas=2 >/dev/null; wait_ready mongos
      router_js 'sh.startBalancer();' >/dev/null || die "Could not start the balancer"
    fi
    pbm backup --wait
    pbm config --set pitr.enabled=true
    log "Verify your data, then start the applications" ;;
  *) die "Second argument: start or finish" ;;
esac
