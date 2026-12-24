# Continuous backup and point-in-time recovery

Uses Percona Backup for MongoDB (PBM) 2.18.0: a `pbm-agent` sidecar in every data pod streams the oplog to object storage, and a CronJob takes a nightly snapshot.

> **Read first**
> - Percona does **not** name MongoDB 9.0 as supported.
> - This has **not been run**. Prove a full restore on a test cluster before relying on it.
> - "Real-time" is not zero loss: slices are uploaded every minute, so the newest data can be lost if everything fails at once.

## What you need

- An S3 (or compatible) bucket used only for backups, outside the Kubernetes cluster, encrypted, with no lifecycle rule that deletes files.
- Outbound network access from the pods to it.
- Room for the sidecars: 100 millicores and 256 MiB requested per data pod.

## Enable

```bash
cp backup/storage.yaml.example backup/storage.yaml
```

Edit bucket, region and keys, then run the line for your cluster:

```bash
./backup/scripts/enable.sh replica-set backup/storage.yaml
```

```bash
./backup/scripts/enable.sh sharded backup/storage.yaml
```

```bash
./backup/scripts/enable.sh converted backup/storage.yaml
```

The script creates the `pbm` user in every set, rolls the pods to add the sidecar, stores the storage settings, takes the first backup and starts the stream. Then delete `storage.yaml`, and copy the `mongodb-pbm` password to your vault. The `pbm` role can do anything in the database.

From now on change manifests only through `enable.sh`; the plain deploy scripts refuse, so they cannot remove the sidecar. For `replica-set` and `converted`, the old nightly `mongodump` CronJob is suspended.

## Check

```bash
./backup/scripts/pbm.sh sharded status
```

```bash
./backup/scripts/pbm.sh sharded list
```

`status` must show every agent as OK and `list` a point-in-time range that keeps advancing. Alert on a failed `pbm-snapshot` Job, on restarting sidecars, and on **no new objects in the bucket for 15 minutes** (monitor this from outside the cluster).

Nightly snapshot at 01:30 (cluster time); backups older than 30 days are removed.

## Restore to a point in time

**A full logical restore drops all user databases on the target.** To recover a few documents, restore into a test cluster and copy them back.

1. Stop the applications.
2. Pick a time (UTC) just before the mistake, inside a range from `pbm list`.

```bash
./backup/scripts/restore.sh sharded start 2026-12-23T14:27:00
```

3. Watch `pbm.sh sharded status` until it finishes.

```bash
./backup/scripts/restore.sh sharded finish
```

4. Verify the data, then start the applications.

For sharded clusters the script stops the balancer and scales the routers to zero, and restores them in `finish`.

## Restore into another cluster

Deploy the same version and shard count, run `enable.sh` **without** a storage file, then apply the storage settings with `pbm.sh MODE config --file`, followed by `config --force-resync`. Leave point-in-time recovery off and suspend the `pbm-snapshot` CronJob, so the test cluster never writes to the production prefix. If set names differ (for example `rs-prod` to `shard1`), add `--replset-remapping="shard1=rs-prod"` (target=source) to the restore.

## Monthly restore test

- [ ] Write a marker, note the time, delete it
- [ ] Restore a test cluster to that time and find the marker
- [ ] Record how long it took
- [ ] Delete one data pod and confirm the stream continues

## Limits

Logical backups only, so large data restores slowly. Do not change the feature compatibility version between backup and restore. Renaming databases or collections can break oplog replay. Sharded time series are not supported. Back up certificates, CA keys, secrets and these manifests separately.
