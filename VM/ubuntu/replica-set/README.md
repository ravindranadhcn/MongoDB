# MongoDB 9.0.9 3-node replica set on Ubuntu

These scripts have **not** been run on real servers. Rehearse on test VMs first.

## Servers

- Ubuntu 22.04, 24.04 or 26.04, x86_64 with AVX or ARMv8.2-A, kernel outside 6.19 to 7.0.13
- 3 VMs, each 4 vCPU and 16 GB as a starting point, with an empty SSD data disk, in three zones
- Fixed private IPs, DNS names, SSH access with sudo, and internet access to the MongoDB package repository
- Data directory `/var/lib/mongodb`, service user `mongodb`, firewall `ufw`, packages installed with `apt`

## On your admin machine

Run these from this folder.

**1. Settings.** Edit server names and IPs, `DATA_DISK`, `APP_CIDRS`, `ADMIN_CIDRS` (must include your own address) and `CERT_ORG`.

```bash
cp config/cluster.env.example config/cluster.env
```

**2. Certificates.**

```bash
./scripts/01-generate-certs.sh
```

Move `certs/ca-private/` to offline storage.

**3. Copy to the servers.**

```bash
./scripts/02-push-kit.sh YOUR_SSH_USER
```

## On the servers

Log in, run `cd ~/mongodb-kit`, then the steps below.

**4. Prepare and install** (all 3).

```bash
sudo ./scripts/03-preflight.sh
```

```bash
sudo ./scripts/04-prepare-os.sh --format-disk
```

```bash
sudo ./scripts/05-install-mongodb.sh
```

**5. Configure and start MongoDB** (all 3).

```bash
sudo ./scripts/06-configure-mongod.sh
```

**6. Form the replica set** (node 1 only).

```bash
sudo ./scripts/07-init-replica-set.sh
```

Copy `/etc/mongodb-ops/monitor.env` to nodes 2 and 3 (and `backup.env` to the backup node), keeping mode 600, as printed by step 7.

**7. Health checks** (every node; add `--with-backup` on one node only).

```bash
sudo ./scripts/08-install-ops.sh
```

**8. Verify** (any node).

```bash
sudo ./scripts/09-verify-cluster.sh
```

## After installing

- Run the failover test (`sudo /opt/mongodb-ops/ops/failover-test.sh`) before go-live.
- Copy the passwords to your vault and remove the files you no longer need from `/etc/mongodb-ops`.
- For point-in-time recovery, the kit's nightly dump is not enough; use a continuous backup tool.

## If something fails

```bash
sudo journalctl -u mongod -n 100 --no-pager
```

Check the firewall with `sudo ufw status`.
