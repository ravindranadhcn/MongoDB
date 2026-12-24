# MongoDB operations runbook

Commands run on the nodes unless stated otherwise. Tools marked **(admin)** need `/etc/mongodb-ops/admin.env`. If you deleted it, recreate it from your vault, run the tool, then delete it again:

```text
MDB_USER='admin'
MDB_PASSWORD='the password'
```

Restrict it with `sudo chmod 600 /etc/mongodb-ops/admin.env`.

**The rule for all maintenance:** work on one node at a time, secondaries first and the primary last. Wait until the health check is clean before moving to the next node.

## Check health

```bash
sudo /opt/mongodb-ops/ops/health-check.sh
```

```bash
journalctl -u mongodb-health-check -n 50
```

| Check | Warning | Critical |
|---|---|---|
| Member state, missing primary | | Any problem |
| Replication lag | 10 s | 60 s |
| Data disk used | 75% | 90% |
| Oplog window, once the oplog is full | Under 24 h | |
| Certificate expiry | 30 days | 7 days |
| Latest backup (backup node) | Older than 26 h | |

The limits are at the top of `health-check.sh`.

## Test failover (admin)

Do this before go-live and then every quarter, with the application running.

```bash
sudo /opt/mongodb-ops/ops/failover-test.sh
```

## Back up now

On the backup node:

```bash
sudo systemctl start mongodb-backup.service
```

```bash
journalctl -u mongodb-backup -n 20
```

## Restore (admin)

Test this every month. Restoring next to the live data is the safe way to check a backup:

```bash
sudo /opt/mongodb-ops/ops/restore.sh /var/backups/mongodb/FILE.archive.gz --ns 'appdb.*' --to 'appdb_check.*'
```

Compare document counts, then drop `appdb_check`.

To bring back one collection, **replacing** the current one:

```bash
sudo /opt/mongodb-ops/ops/restore.sh /var/backups/mongodb/FILE.archive.gz --ns 'appdb.orders'
```

To restore everything, stop the applications first. This **replaces every collection in the backup**:

```bash
sudo /opt/mongodb-ops/ops/restore.sh /var/backups/mongodb/FILE.archive.gz
```

- Users and roles are never changed by a restore. After rebuilding a lost cluster, step 8 of the installation creates the standard users; create any others again yourself.
- With `--ns`, the restored data is not adjusted to a single point in time, so collections that were being written during the backup may differ slightly.

## Restart a node

On a secondary:

```bash
sudo systemctl restart mongod
```

For the primary, hand over the role first. In `mongosh` as admin run `rs.stepDown()`, check that another node is primary, then restart.

## Install a patch release (for example 9.0.9 to 9.0.10)

1. Read the release notes and take a backup.
2. Set `MONGO_VERSION` in `~/mongodb-kit/config/cluster.env` on every node.
3. On one secondary, run the three commands below, then the health check.
4. Repeat on the other secondary.
5. Step down the primary and repeat there.

```bash
sudo systemctl stop mongod
```

```bash
sudo ./scripts/05-install-mongodb.sh
```

```bash
sudo systemctl start mongod
```

A major upgrade also needs the `setFeatureCompatibilityVersion` step. Follow MongoDB's upgrade guide for that version.

## Renew certificates

Node certificates last 825 days. On the admin machine, with `certs/ca-private/` restored from offline storage:

```bash
./scripts/01-generate-certs.sh --renew
```

```bash
./scripts/02-push-kit.sh YOUR_SSH_USER
```

Pushing replaces the kit's settings on the nodes with your admin copy, so check first that it is up to date. Then, one node at a time, in `~/mongodb-kit`:

```bash
sudo ./scripts/06-configure-mongod.sh
```

Restart that node as described above. To **replace the CA itself**, a different procedure is needed: first distribute a `ca.crt` that contains both the old and the new CA, to nodes and applications.

## Replace a node, or resync one that is too far behind

A node that was down longer than the oplog window cannot catch up. It needs a new full copy.

**Same VM:** confirm with `rs.status()` that the other two nodes are healthy, and that this node is **not** the primary. Then stop `mongod`, move the contents of its data directory (`/var/lib/mongodb` on Ubuntu, `/var/lib/mongo` on RHEL) elsewhere, and start `mongod`. It copies all data from another member. Delete the old files only when it is `SECONDARY`.

**New VM:** give it the old hostname and IP, push the kit, and run installation steps 4 to 7. It joins and copies the data by itself. Then run step 9.

## Two nodes lost

The survivor is read-only. First try to bring one of the others back: that restores writes without data loss.

Only if both are permanently gone, reconfigure the survivor in `mongosh` as admin. Writes that had not reached it are lost. `N` is its position in `cfg.members`.

```text
cfg = rs.conf()
cfg.members = [cfg.members[N]]
rs.reconfig(cfg, { force: true })
```

Add replacement nodes with `rs.add()` as soon as possible.

## Find slow queries

Operations slower than 100 ms are logged:

```bash
sudo grep '"Slow query"' /var/log/mongodb/mongod.log | tail -5
```

A `COLLSCAN` in `planSummary` usually means an index is missing.
