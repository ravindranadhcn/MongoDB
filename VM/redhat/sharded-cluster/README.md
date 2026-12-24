# MongoDB 9.0.9 sharded cluster on Red Hat Linux

These scripts have **not** been run on real servers. Rehearse on test VMs first.

## Servers

- RHEL, Rocky, AlmaLinux or Oracle Linux (RHCK) 8, 9 or 10, x86_64 with AVX or ARMv8.2-A, kernel outside 6.19 to 7.0.13
- 11 VMs: 2 routers (4 vCPU, 8 GB), 3 config servers (4 vCPU, 8 GB, 50 GB disk), 6 shard members (8 vCPU, 32 GB, SSD data disk), spread over three zones
- Fixed private IPs, DNS names, SSH access with sudo, and internet access to the MongoDB package repository
- Data directory `/var/lib/mongo`, service user `mongod`, firewall `firewalld`, packages installed with `dnf`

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

Move `certs/ca-private/` to offline storage. Copy `secrets/` into your vault.

**3. Copy to the servers.**

```bash
./scripts/02-push-kit.sh YOUR_SSH_USER
```

## On the servers

Log in, run `cd ~/mongodb-kit`, then the steps below.

**4. Prepare and install** (all 11).

```bash
sudo ./scripts/03-preflight.sh
```

```bash
sudo ./scripts/04-prepare-os.sh --format-disk
```

```bash
sudo ./scripts/05-install-mongodb.sh
```

**5. SELinux policy** (every server; routers are skipped). Installed for releases 8 and 9. MongoDB documents no policy for release 10, so the script only warns there.

```bash
sudo ./scripts/05b-selinux-policy.sh
```

**6. Start config and shard servers** (9 servers, not routers).

```bash
sudo ./scripts/06-configure-node.sh
```

**7. Initiate the replica sets** (on `cfg1`, then `shard1a`, then `shard2a`).

```bash
sudo ./scripts/07-init-replica-set.sh
```

**8. Start the routers** (both).

```bash
sudo ./scripts/06-configure-node.sh
```

**9. Create the cluster** (first router).

```bash
sudo ./scripts/08-init-cluster.sh
```

**10. Health checks and backup** (all 11; set `BACKUP_MODE` first if you want the dump job).

```bash
sudo ./scripts/09-install-ops.sh
```

**11. Verify** (first router).

```bash
sudo ./scripts/10-verify-cluster.sh
```

Nothing is sharded until you choose shard keys, for example `sh.shardCollection("appdb.orders", { customerId: "hashed" })`.

## After installing

- Run the failover test (`sudo /opt/mongodb-ops/ops/failover-test.sh shard1`, on a router, for each set) before go-live.
- Copy the passwords to your vault and remove the files you no longer need from `/etc/mongodb-ops`.
- For point-in-time recovery, the kit's nightly dump is not enough; use a continuous backup tool.

## If something fails

```bash
sudo journalctl -u mongod -n 100 --no-pager
```

If SELinux may be blocking it:

```bash
sudo ausearch -m avc -ts recent
```

Do not leave SELinux permissive as the fix.
