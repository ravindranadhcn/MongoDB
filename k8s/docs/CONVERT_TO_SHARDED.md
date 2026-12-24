# Convert the replica set to a sharded cluster in place

Turns `rs-prod` (namespace `mongodb`) into the first shard and adds a second one, without moving its data or changing namespace.

> **Not tested on a real cluster.** Rehearse on a copy, with your application under load.

## What "no downtime" means

There is no planned outage, but each primary restart pauses writes for a few seconds, and applications need a rolling restart to use the routers. This needs retryable writes and at least two application instances.

## Requirements

- Replica set healthy, deployed with `overlays/production`, MongoDB 9.0.9.
- Room for 8 more pods: about 11 more CPU and 40 GiB requested.
- `certs/ca.crt` and `certs/ca-private/ca.key` restored from offline storage.
- A tested backup. Continuous backup not yet enabled (enable it after converting).

## Step 1: add the new servers (production unchanged)

```bash
./convert/scripts/01-add-servers.sh
```

This issues certificates for `cfg`, `shard2` and `mongos` with the same CA and organisation, deploys them beside `rs-prod`, initiates them and creates the users on the config servers with the **same passwords**.

## Step 2: make rs-prod the first shard

**Point of no return.** MongoDB documents no way back once a replica set is added as a shard.

```bash
./convert/scripts/02-convert-replica-set.sh
```

The script rolls `rs-prod` with `clusterRole: shardsvr`, suspends the old nightly dump, runs `addShard` and stops the balancer.

## Step 3: move applications to the routers

Restart one application instance at a time with this string (no `replicaSet`):

```text
mongodb://app_user:PASSWORD@mongos-0.mongos-svc.mongodb.svc.cluster.local:27017,mongos-1.mongos-svc.mongodb.svc.cluster.local:27017/appdb?tls=true&authSource=appdb
```

Application namespaces already labelled `mongodb-access=true` can reach the routers. Move jobs, reports and admin scripts too. With one shard, direct connections still work; after a second shard is added, most direct commands are blocked.

## Step 4: add the second shard

```bash
./convert/scripts/03-add-second-shard.sh
```

It refuses to continue while it sees direct application connections, and asks you to confirm a full business cycle has passed. It can only see connections open at that moment.

## Step 5: shard collections

```text
sh.shardCollection("appdb.orders", { customerId: "hashed" })
db.getSiblingDB("appdb").orders.getShardDistribution()
```

Choose a key with many values that your common queries filter on. Unique indexes must start with the shard key.

## After converting

- **Do not use `scripts/03-deploy.sh`, `04`, `05` or `restore.sh` any more;** they refuse to run. Changing manifests: apply `convert/stage2-shardsvr`, or `backup/converted` once backup is on.
- Verify: `kubectl -n mongodb get pods,jobs`, and `sh.status()` on a router.
- Turn on backup: `./backup/scripts/enable.sh converted backup/storage.yaml`.
- Renew certificates with `./convert/scripts/renew-certs.sh` (it also works with backup enabled, as it only restarts pods).

## Rollback

| Stage | How to back out |
| --- | --- |
| After step 1 | Delete the `cfg`, `shard2` and `mongos` StatefulSets and their claims |
| During step 2, before `addShard` | Apply `overlays/production` again (rolling restart) |
| After `addShard` | No direct way back. Keep one shard and point applications at `rs-prod` only as a temporary measure |
| After the second shard | Drain it (`startShardDraining`, `commitShardRemoval`) |
