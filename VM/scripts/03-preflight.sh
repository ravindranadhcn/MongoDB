#!/usr/bin/env bash
# Read-only checks. Changes nothing. Run on every node before installing.
#   sudo ./scripts/03-preflight.sh
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root; detect_os; detect_node
FAILS=0
bad() { printf '\033[0;31m[FAIL]\033[0m %s\n' "$*"; FAILS=$((FAILS + 1)); }
# ver_ge A B : true if version A >= B
ver_ge() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$2" ]; }

log "OS: $OS_NAME"
log "This is node $NODE_NUM: $NODE_HOST ($NODE_IP)"

arch="$(uname -m)"
case "$arch" in
  x86_64) if grep -qw avx /proc/cpuinfo; then log "CPU: x86_64 with AVX"; else
            bad "CPU has no AVX. MongoDB 5.0+ will not start. Use the VM CPU type 'host' or similar."; fi ;;
  aarch64) if grep -qw atomics /proc/cpuinfo; then log "CPU: ARM64 (ARMv8.2-A class)"; else bad "ARM CPU older than ARMv8.2-A"; fi ;;
  *) bad "Unsupported CPU architecture: $arch" ;;
esac

k="$(uname -r | grep -oE '^[0-9]+(\.[0-9]+)*')"
if ! ver_ge "$k" 4.18; then bad "Kernel $k is older than 4.18"
elif ver_ge "$k" 6.19 && ! ver_ge "$k" 7.0.14; then
  if [ "$OS_FAMILY" = debian ] && [[ "$(uname -r)" == 7.0.0-* ]]; then
    warn "Kernel $(uname -r): 6.19 to 7.0.13 can crash MongoDB. Ubuntu reports every 7.0 kernel as 7.0.0; confirm yours includes upstream 7.0.14: cat /proc/version_signature"
  else bad "Kernel $k: versions 6.19 to 7.0.13 can crash MongoDB. Use 7.0.14 or later."; fi
else log "Kernel: $(uname -r)"; fi

mem=$(awk '/MemTotal/{print int($2/1024/1024)}' /proc/meminfo); cpus=$(nproc)
if [ "$mem" -ge 7 ]; then log "RAM: ${mem} GB"; else warn "RAM: ${mem} GB (8 GB or more recommended)"; fi
if [ "$cpus" -ge 2 ]; then log "vCPU: $cpus"; else warn "vCPU: $cpus (2 or more recommended)"; fi

for i in 0 1 2; do
  got="$(getent ahostsv4 "${NODE_HOSTS[$i]}" | awk 'NR==1{print $1}' || true)"
  if [ "$got" = "${NODE_IPS[$i]}" ]; then log "DNS: ${NODE_HOSTS[$i]} -> $got"
  elif [ "${MANAGE_ETC_HOSTS:-no}" = yes ]; then info "DNS: ${NODE_HOSTS[$i]} will be added to /etc/hosts"
  else bad "DNS: ${NODE_HOSTS[$i]} resolves to '${got:-nothing}', expected ${NODE_IPS[$i]}"; fi
done

if [ -n "${DATA_DISK:-}" ]; then
  if [ ! -b "$DATA_DISK" ]; then bad "DATA_DISK $DATA_DISK is not a block device"
  else log "Data disk: $DATA_DISK ($(lsblk -dno SIZE "$DATA_DISK" | xargs))"; fi
elif mountpoint -q "$DB_PATH"; then log "Data directory $DB_PATH is a separate mount"
else warn "DATA_DISK is empty and $DB_PATH is not a separate mount: data will share the OS disk"; fi

if [ -f "$KIT_DIR/certs/$NODE_HOST.pem" ] && [ -f "$KIT_DIR/certs/ca.crt" ]; then log "Certificate files present"
else bad "certs/$NODE_HOST.pem or certs/ca.crt is missing"; fi
[ -e "$KIT_DIR/certs/ca-private" ] && bad "The CA private key is on this node. Remove certs/ca-private."

if [ -d "$DB_PATH" ] && [ -n "$(ls -A "$DB_PATH" 2>/dev/null | grep -v '^lost+found$' || true)" ]; then
  warn "$DB_PATH is not empty: an earlier installation?"
fi
if command -v getenforce >/dev/null; then info "SELinux: $(getenforce) (see 'SELinux' in the guide)"; fi

echo
[ "$FAILS" -eq 0 ] || die "$FAILS check(s) failed. Fix them before continuing."
log "Preflight passed"
