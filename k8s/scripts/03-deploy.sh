#!/usr/bin/env bash
#   ./scripts/03-deploy.sh               production overlay
#   ./scripts/03-deploy.sh test          small settings for a test cluster
set -euo pipefail
. "$(dirname "$0")/lib.sh"
overlay="${1:-production}"
[ -d "$K8S_DIR/overlays/$overlay" ] || die "No such overlay: $overlay"
confirm_context
not_converted; no_sidecar
kc get secret mongodb-tls mongodb-users >/dev/null || die "Run 02-create-secrets.sh first"
kubectl apply -k "$K8S_DIR/overlays/$overlay"
info "Waiting for the three pods (first start downloads the image)"
kc rollout status statefulset/mongodb --timeout=15m || die "Pods are not ready: kubectl -n $NS describe pods"
log "All pods are ready"
