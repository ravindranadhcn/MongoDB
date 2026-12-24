# MongoDB 3-node replica set: installation guide

This guide builds a MongoDB Community 9.0.9 replica set on three Linux VMs, with TLS, authentication, health checks and nightly backups.

![Architecture](architecture-diagram.png)

## 1. How the cluster works

- **One primary, two secondaries.** The primary accepts all writes. The secondaries copy its operation log (oplog) and hold full copies of the data. All three nodes are identical, so any of them can become primary. The diagram shows node 2 in that role; straight after installation it is node 1.
- **One node can fail.** The remaining two are a majority and elect a new primary if needed, typically within about 12 seconds. If two nodes fail, the last one becomes read-only.
- **Writes are confirmed by a majority.** This is MongoDB's default for three data nodes. A confirmed write survives the loss of any one node.
- **Everything uses TLS.** Nodes identify each other with X.509 certificates. MongoDB recommends keyfiles only for test and development. Applications log in with a username and password over TLS.

Put each VM in a different availability zone, or at least on a different physical host. Three VMs on one host fail together.

## 2. Before you start

**Three VMs, each with:**

| Item | Minimum | Suggested starting point |
|---|---|---|
| OS | Ubuntu 22.04, 24.04 or 26.04; or RHEL, Rocky, AlmaLinux 8, 9 or 10 | Same version on all three |
| CPU | 2 vCPU, x86_64 with AVX or ARMv8.2-A | 4 or more vCPU |
| RAM | 8 GB | 16 GB or more, enough for indexes and frequently used data |
| OS disk | 30 GB | 50 GB |
| Data disk | Separate, empty SSD | 2 to 3 times the expected data size |
| Backup space (one node) | `BACKUP_DIR` on its own disk | Several full backups |

Oracle Linux is accepted by the scripts, but MongoDB supports it only with the Red Hat Compatible Kernel, not UEK.

**Also needed:**

- Fixed private IPs, and DNS names that resolve on the nodes **and** on the application servers.
- A user with `sudo` on each VM, reachable by SSH from your admin machine.
- Outbound HTTPS from the VMs to `repo.mongodb.org` and `pgp.mongodb.com`.

**Network ports:**

| From | To | Port |
|---|---|---|
| Each node | Each other node | TCP 27017 |
| Application servers | All nodes | TCP 27017 |
| Admin network | All nodes | TCP 22 and 27017 |

If your cloud has security groups, open the same ports there. Never expose 27017 to the internet.

## 3. Install

Steps 1 to 3 run on your admin machine, from this folder. A Mac or Linux machine works.

### Step 1. Fill in the settings

```bash
cp config/cluster.env.example config/cluster.env
```

Edit `config/cluster.env`. These need your values:

| Setting | What to enter |
|---|---|
| `NODE1_HOST` to `NODE3_IP` | DNS name and private IP of each VM |
| `DATA_DISK` | The empty data disk, for example `/dev/sdb`. Check with `lsblk` on the VM |
| `APP_CIDRS` | Networks of your application servers |
| `ADMIN_CIDRS` | Networks you connect from. **It must include your own address, or the firewall will lock you out of SSH** |
| `CERT_ORG` | Your organisation's name |
| `APP_DB`, `APP_USER` | Application database and login |

If the data disk has a different name on each VM, edit `DATA_DISK` in `~/mongodb-kit/config/cluster.env` on each one after step 3.

### Step 2. Create the certificates

```bash
./scripts/01-generate-certs.sh
```

Choose a passphrase for the certificate authority (CA) and store it in your password vault. Then move `certs/ca-private/` to offline storage. Anyone holding that key and passphrase can create a certificate that the cluster trusts as a member.

**Using your company's CA instead?** Skip the script and provide `certs/ca.crt` and one `certs/<hostname>.pem` (certificate, then key) per node. Every node certificate must come from the same CA, have identical O and OU values, include the hostname, `localhost` and `127.0.0.1` as subject alternative names, and allow both server and client authentication. No other certificate from that CA may use the same O and OU.

### Step 3. Copy the kit to the nodes

```bash
./scripts/02-push-kit.sh YOUR_SSH_USER
```

Each node gets the scripts, the settings and only its own certificate, in `~/mongodb-kit`.

### Step 4. Check each node

Run steps 4 to 7 on **all three nodes**. Connect by SSH, then:

```bash
cd ~/mongodb-kit
```

```bash
sudo ./scripts/03-preflight.sh
```

This changes nothing. Fix every `[FAIL]` before going on. If the CPU has no AVX, change the VM's CPU type to `host` (Proxmox, KVM) or raise the EVC level (VMware).

### Step 5. Prepare the operating system

```bash
sudo ./scripts/04-prepare-os.sh --format-disk
```

`--format-disk` creates an XFS filesystem on `DATA_DISK`. The script refuses if the disk has partitions, a filesystem or any other signature. Leave the option out if the data directory is already mounted.

**Keep this SSH session open** and check that you can open a second one before you disconnect.

The script sets time synchronisation, kernel settings, huge pages, readahead and the firewall. MongoDB 8.0 and later need transparent huge pages **on**. Many older guides say to turn them off, which is only right for 7.0 and earlier.

### Step 6. Install MongoDB

```bash
sudo ./scripts/05-install-mongodb.sh
```

The version is pinned, so routine OS updates will not upgrade MongoDB.

### Step 7. Configure and start MongoDB

```bash
sudo ./scripts/06-configure-mongod.sh
```

Wait until all three nodes report `mongod is running`. **On RHEL-family systems, read [SELinux](#6-selinux-rhel-family) first.**

### Step 8. Create the replica set

On **node 1 only**:

```bash
sudo ./scripts/07-init-replica-set.sh
```

This joins the nodes and creates four users with generated passwords:

| File in `/etc/mongodb-ops/` | User | Do this |
|---|---|---|
| `admin.env` | `admin`, full control | Store in your vault. Delete the file after step 10 |
| `app.env` | Application user, read and write on `APP_DB` only | Pass to the application team securely, then delete |
| `monitor.env` | `monitor`, read-only status | Copy to nodes 2 and 3 |
| `backup.env` | `backup` | Copy to the backup node (node 3 in the diagram) |

Copy the files from your admin machine, so that the nodes do not need SSH access to each other. This needs passwordless `sudo`; otherwise create the files by hand with the same content.

```bash
for n in NODE2_IP NODE3_IP; do ssh USER@NODE1_IP 'sudo cat /etc/mongodb-ops/monitor.env' | ssh USER@$n 'sudo sh -c "umask 077; mkdir -p /etc/mongodb-ops; cat > /etc/mongodb-ops/monitor.env"'; done
```

```bash
ssh USER@NODE1_IP 'sudo cat /etc/mongodb-ops/backup.env' | ssh USER@NODE3_IP 'sudo sh -c "umask 077; cat > /etc/mongodb-ops/backup.env"'
```

### Step 9. Schedule health checks and backups

On nodes 1 and 2:

```bash
sudo ./scripts/08-install-ops.sh
```

On node 3, which also runs the backups:

```bash
sudo ./scripts/08-install-ops.sh --with-backup
```

Then set up alerting and off-site copies ([section 5](#5-alerting-and-off-site-backups)). Until you do, failures appear only in the system journal and backups exist only on node 3.

### Step 10. Verify

On node 1:

```bash
sudo ./scripts/09-verify-cluster.sh
```

It checks replication to all three nodes, that connections without TLS or login are refused, and the OS settings. It tests the OS settings only on the node where it runs. Review any startup warnings it lists.

## 4. Connect your application

Give the application team `certs/ca.crt` (not secret) and this connection string:

```text
mongodb://app_user:PASSWORD@mongo1.example.internal:27017,mongo2.example.internal:27017,mongo3.example.internal:27017/appdb?replicaSet=rs-prod&tls=true&tlsCAFile=/path/to/ca.crt&authSource=appdb&retryWrites=true&w=majority
```

- List all three hosts, so the application can connect when one is down.
- Do not put a load balancer in front of the nodes. The driver finds the primary itself.
- Reads go to the primary by default. Add `readPreference=secondaryPreferred` only where slightly old data is acceptable.
- Never use `tlsAllowInvalidCertificates`. If TLS fails, fix the name or the CA file.

To connect as an administrator from a node, enter the password when asked:

```bash
mongosh "mongodb://mongo1.example.internal,mongo2.example.internal,mongo3.example.internal/admin?replicaSet=rs-prod" --tls --tlsCAFile /etc/mongodb/tls/ca.crt -u admin
```

## 5. Alerting and off-site backups

Both use a small script that you provide. Make each one executable (`chmod 700`).

**`/etc/mongodb-ops/alert.sh`**, on every node, is called with a severity and a message. While a problem lasts, it is called every 5 minutes.

```text
#!/bin/sh
logger -p daemon.crit -t mongodb-alert "$1: $2"
# Add your own channel: e-mail, PagerDuty, a chat webhook...
```

The health check runs on the node itself, so it cannot report a VM that is switched off. The other two nodes will report it as unreachable, but also monitor the VMs from outside.

**`/etc/mongodb-ops/post-backup.sh`**, on the backup node, is called with the path of the new backup. A backup counts as failed if this script fails.

```text
#!/bin/sh
set -e
aws s3 cp "$1" s3://YOUR-BUCKET/mongodb/ --sse
aws s3 cp "$1.sha256" s3://YOUR-BUCKET/mongodb/ --sse
```

Backups contain all your data and are not encrypted by the script. Use encrypted storage with restricted access.

**Know the limits.** You can restore to the time of the last nightly backup, so up to 24 hours of changes could be lost in a disaster that hits all nodes. Logical backups also become slow as data grows, roughly beyond a few hundred GB. For point-in-time recovery or large databases, use volume snapshots, Percona Backup for MongoDB, or MongoDB Ops Manager (Enterprise).

## 6. SELinux (RHEL family)

Keep SELinux enforcing. The kit uses the package's default data path, log path and port, which MongoDB's SELinux policy requires. MongoDB publishes that policy separately. Install it on each node before step 7:

```bash
sudo dnf install -y git make checkpolicy policycoreutils selinux-policy-devel
```

```bash
git clone https://github.com/mongodb/mongodb-selinux && cd mongodb-selinux && make && sudo make install
```

If `mongod` still fails to start, look for denials with `sudo ausearch -m AVC -ts recent`. MongoDB documents that server-side JavaScript crashes under SELinux, which is one reason the kit turns it off.

## 7. Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| `mongod` exits at once with `Illegal instruction` | The CPU has no AVX. Change the VM's CPU type |
| `mongod did not start` | Read `/var/log/mongodb/mongod.log` and `journalctl -u mongod`. Usual causes: file ownership, SELinux, wrong `NODE_IP` |
| `mongod` is skipped at boot | The data disk is not mounted. The kit prevents a start on an empty directory. Check `findmnt` and `/etc/fstab` |
| Step 8: `Cannot reach mongod` | Test with `nc -vz HOST 27017`. Check DNS, the VM firewall, and cloud security groups |
| Step 8: `Node 1 is not primary` | Another node won the first election. Restart `mongod` on that node so the role moves, then re-run step 8. Repeat if node 3 or 2 takes over instead of node 1 |
| Certificate or hostname error | The name used is not in the certificate. Connect with the exact names from `cluster.env` |
| Node stuck in `RECOVERING` or `STARTUP2` | `STARTUP2` is normal during the first copy of the data. For `RECOVERING`, see "Replace a node" in the runbook |
| Locked out of SSH | Use the cloud or hypervisor console and correct the rule with `ufw` or `firewall-cmd` |

## 8. Go-live checklist

- [ ] The full procedure was rehearsed on test VMs
- [ ] Verification passes, and startup warnings were reviewed
- [ ] The three VMs are on different hosts or zones
- [ ] The failover test passed with the real application running
- [ ] A backup was restored successfully (see the runbook)
- [ ] Backups are copied off the server
- [ ] A test alert reached a person
- [ ] The admin password is in the vault; `admin.env` and `app.env` are deleted
- [ ] The CA key is offline
- [ ] Certificate expiry is in the team calendar

## 9. Not included in MongoDB Community

Built-in encryption of data files, audit logging and LDAP login need MongoDB Enterprise. On Community, use disk encryption from your cloud provider or LUKS.

## References

- [Production notes](https://www.mongodb.com/docs/manual/administration/production-notes/)
- [TCMalloc and huge pages](https://www.mongodb.com/docs/manual/administration/tcmalloc-performance/)
- [X.509 authentication](https://www.mongodb.com/docs/manual/core/security-x.509/)
- [MongoDB 9.0 release notes](https://www.mongodb.com/docs/manual/release-notes/9.0/)
- [Supported platforms](https://www.mongodb.com/docs/community-platform-support/)
- [SELinux policy](https://www.mongodb.com/docs/manual/tutorial/selinux/mongodb-policy/)
