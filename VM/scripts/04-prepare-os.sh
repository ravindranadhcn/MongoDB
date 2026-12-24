#!/usr/bin/env bash
# Prepares the OS: time sync, data disk, kernel settings, huge pages, firewall.
# Run on every node. Safe to re-run.
#   sudo ./scripts/04-prepare-os.sh [--format-disk]
# --format-disk lets it create XFS on DATA_DISK, and only if the disk is blank.
set -euo pipefail
. "$(dirname "$0")/lib/common.sh"
load_config; require_root "$@"; detect_os; detect_node
FORMAT=no; [ "${1:-}" = "--format-disk" ] && FORMAT=yes

info "Installing base packages"
if [ "$OS_FAMILY" = debian ]; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq curl gnupg ca-certificates chrony xfsprogs numactl logrotate openssl iproute2 util-linux tzdata >/dev/null
  [ "${MANAGE_FIREWALL:-yes}" = yes ] && apt-get install -y -qq ufw >/dev/null
  systemctl enable --now chrony >/dev/null 2>&1 || warn "Could not start chrony"
else
  dnf install -y -q ca-certificates chrony xfsprogs numactl logrotate openssl iproute util-linux tzdata
  command -v curl >/dev/null || dnf install -y -q curl
  [ "${MANAGE_FIREWALL:-yes}" = yes ] && dnf install -y -q firewalld
  systemctl enable --now chronyd >/dev/null 2>&1 || warn "Could not start chronyd"
fi
log "Base packages and time sync"

if [ "${MANAGE_ETC_HOSTS:-no}" = yes ]; then
  for i in 0 1 2; do
    grep -qE "^${NODE_IPS[$i]//./\\.}[[:space:]].*${NODE_HOSTS[$i]//./\\.}([[:space:]]|\$)" /etc/hosts ||
      echo "${NODE_IPS[$i]} ${NODE_HOSTS[$i]}" >> /etc/hosts
  done
  log "/etc/hosts entries"
fi

# --- Data disk ----------------------------------------------------------------
if [ -n "${DATA_DISK:-}" ]; then
  [ -b "$DATA_DISK" ] || die "$DATA_DISK is not a block device"
  if mountpoint -q "$DB_PATH"; then
    log "$DB_PATH is already mounted"
  else
    fstype="$(blkid -p -s TYPE -o value "$DATA_DISK" 2>/dev/null || true)"
    if [ -z "$fstype" ]; then
      [ "$(lsblk -nro NAME "$DATA_DISK" | wc -l)" -eq 1 ] || die "$DATA_DISK has partitions. Refusing to format it."
      [ -z "$(wipefs -n "$DATA_DISK")" ] || die "$DATA_DISK carries an existing signature. Refusing to format it."
      [ "$FORMAT" = yes ] || die "$DATA_DISK is blank. Re-run with --format-disk to create XFS on it."
      mkfs.xfs -q "$DATA_DISK"; log "Created XFS on $DATA_DISK"
    elif [ "$fstype" != xfs ]; then
      die "$DATA_DISK already contains $fstype. Refusing to touch it."
    fi
    if [ -d "$DB_PATH" ] && [ -n "$(ls -A "$DB_PATH")" ]; then
      die "$DB_PATH already holds files that the mount would hide. Move them first."
    fi
    uuid="$(blkid -s UUID -o value "$DATA_DISK")"
    mkdir -p "$DB_PATH"
    grep -q "UUID=$uuid" /etc/fstab || echo "UUID=$uuid $DB_PATH xfs defaults,noatime,nofail,x-systemd.device-timeout=30s 0 0" >> /etc/fstab
    systemctl daemon-reload
    mount "$DB_PATH"
    command -v restorecon >/dev/null && restorecon -R "$DB_PATH"
    log "Mounted $DATA_DISK at $DB_PATH"
  fi
fi

# --- Kernel settings ----------------------------------------------------------
cat > /etc/sysctl.d/99-mongodb.conf <<'CONF'
# Swap only to avoid running out of memory
vm.swappiness = 1
# Needed by the TCMalloc allocator in MongoDB 8.0+
vm.overcommit_memory = 1
# Room for many connections and WiredTiger mappings
vm.max_map_count = 262144
vm.zone_reclaim_mode = 0
# Detect dead peers quickly, for faster failover
net.ipv4.tcp_keepalive_time = 120
net.ipv4.tcp_retries2 = 5
# Accept bursts of connections, e.g. applications reconnecting after failover
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
CONF
if [ -e /proc/sys/vm/force_cgroup_v2_swappiness ]; then
  echo "vm.force_cgroup_v2_swappiness = 1" >> /etc/sysctl.d/99-mongodb.conf
fi
sysctl -q -e -p /etc/sysctl.d/99-mongodb.conf || warn "Some kernel settings were not applied (see above)"
log "Kernel settings"

# --- Huge pages and readahead, applied at every boot --------------------------
# MongoDB 8.0+ wants transparent huge pages ON (7.0 and earlier wanted them OFF).
cat > /usr/local/sbin/mongodb-os-tuning.sh <<TUNE
#!/bin/sh
thp=/sys/kernel/mm/transparent_hugepage
echo always > \$thp/enabled
echo defer+madvise > \$thp/defrag
echo 0 > \$thp/khugepaged/max_ptes_none
# Readahead of 32 sectors (16 KB) on the device that holds the data directory
dev=\$(findmnt -no SOURCE --target $DB_PATH 2>/dev/null)
case "\$dev" in /dev/*) blockdev --setra 32 "\$dev" || true ;; esac
exit 0
TUNE
chmod 755 /usr/local/sbin/mongodb-os-tuning.sh
cat > /etc/systemd/system/mongodb-os-tuning.service <<'UNIT'
[Unit]
Description=Huge page and readahead settings for MongoDB
After=local-fs.target tuned.service
Before=mongod.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/mongodb-os-tuning.sh

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable -q mongodb-os-tuning.service
systemctl restart mongodb-os-tuning.service

# tuned would otherwise reset these values when it applies its profile
if systemctl is-active -q tuned 2>/dev/null; then
  base="$(cat /etc/tuned/active_profile 2>/dev/null || true)"
  if [ -n "$base" ] && [ "$base" != mongodb ]; then
    pdir=/etc/tuned; [ -d /etc/tuned/profiles ] && pdir=/etc/tuned/profiles
    mkdir -p "$pdir/mongodb"
    printf '[main]\ninclude=%s\n[vm]\ntransparent_hugepages=always\n[sysctl]\nvm.swappiness=1\n' "$base" > "$pdir/mongodb/tuned.conf"
    tuned-adm profile mongodb && systemctl restart mongodb-os-tuning.service
    log "tuned profile 'mongodb' (based on $base)"
  fi
fi
log "Huge pages: $(cat /sys/kernel/mm/transparent_hugepage/enabled)"

# --- Firewall -----------------------------------------------------------------
if [ "${MANAGE_FIREWALL:-yes}" = yes ]; then
  [ -n "${ADMIN_CIDRS:-}" ] || die "ADMIN_CIDRS is empty: enabling the firewall would block SSH"
  read -ra admin_nets <<<"$ADMIN_CIDRS"
  read -ra app_nets <<<"${APP_CIDRS:-}"
  db_nets=("${NODE_IPS[@]}" "${admin_nets[@]}" ${app_nets[@]+"${app_nets[@]}"})
  # Refuse to cut off the SSH session that is running this script
  client="$(awk '{print $1}' <<<"${SSH_CONNECTION:-$(who -m 2>/dev/null | grep -oE '\([0-9.]+\)' | tr -d '()' || true)}")"
  if [[ "$client" =~ ^[0-9.]+$ ]] && command -v python3 >/dev/null; then
    python3 - "$client" "${admin_nets[@]}" <<'PY' || die "Your SSH client $client is outside ADMIN_CIDRS ($ADMIN_CIDRS). Add it first, or you will be locked out."
import ipaddress, sys
ip = ipaddress.ip_address(sys.argv[1])
sys.exit(0 if any(ip in ipaddress.ip_network(n, strict=False) for n in sys.argv[2:]) else 1)
PY
  fi
  if [ "$OS_FAMILY" = debian ]; then
    for n in "${admin_nets[@]}"; do ufw allow from "$n" to any port "$SSH_PORT" proto tcp >/dev/null; done
    for n in "${db_nets[@]}"; do ufw allow from "$n" to any port "$MONGO_PORT" proto tcp >/dev/null; done
    ufw default deny incoming >/dev/null
    ufw --force enable >/dev/null
  else
    systemctl enable -q --now firewalld
    for n in "${admin_nets[@]}"; do
      firewall-cmd -q --permanent --add-rich-rule="rule family=ipv4 source address=$n port port=$SSH_PORT protocol=tcp accept"
    done
    for n in "${db_nets[@]}"; do
      firewall-cmd -q --permanent --add-rich-rule="rule family=ipv4 source address=$n port port=$MONGO_PORT protocol=tcp accept"
    done
    firewall-cmd -q --reload
  fi
  log "Firewall: port $MONGO_PORT open to nodes, ADMIN_CIDRS and APP_CIDRS only"
fi
log "OS preparation complete on $NODE_HOST"
