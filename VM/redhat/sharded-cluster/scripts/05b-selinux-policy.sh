#!/usr/bin/env bash
# Installs MongoDB's SELinux policy for mongod. Run after 05, before 06.
# It downloads https://github.com/mongodb/mongodb-selinux (MongoDB's own repository),
# builds it and loads it as root.
#   sudo ./scripts/05b-selinux-policy.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os; detect_node
[ "$ROLE" != mongos ] || { log "Router: MongoDB's SELinux policy does not cover mongos; nothing to do"; exit 0; }
command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ] || { warn "SELinux is disabled: policy not installed"; exit 0; }
if [ "$OS_MAJOR" -ge 10 ]; then
  warn "MongoDB documents this policy for releases 8 and 9 only. Nothing installed on $PRETTY_NAME."
  warn "After starting, check for denials: sudo ausearch -m avc -ts recent"
  exit 0
fi
dnf install -y -q git make checkpolicy policycoreutils selinux-policy-devel
src=/usr/local/src/mongodb-selinux
[ -d "$src/.git" ] || git clone -q https://github.com/mongodb/mongodb-selinux "$src"
info "Building policy at commit $(git -C "$src" rev-parse --short HEAD)"
make -C "$src" >/dev/null
make -C "$src" install >/dev/null
log "SELinux policy installed (mode: $(getenforce))"
