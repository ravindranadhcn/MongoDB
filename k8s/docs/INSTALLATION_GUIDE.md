# MongoDB on Kubernetes: step-by-step installation

For MongoDB Community 9.0.9. Part A installs a 3-member replica set, Part B a sharded cluster. Install **one** of them; to move from A to B later, see [CONVERT_TO_SHARDED.md](CONVERT_TO_SHARDED.md).

> These manifests have **not** been applied to a real cluster. Rehearse on a test cluster first.

## Before you start (both)

| Requirement | Replica set | Sharded cluster |
| --- | --- | --- |
| Pods | 3 | 11 (3 config, 2 × 3 shard, 2 routers) |
| CPU and memory requested | 6 CPU, 24 GiB | 17 CPU, 64 GiB |
| Worker nodes | At least 3 | At least 3; 6 or more of 8 CPU and 32 GiB recommended |
| Data volumes | 3 × 100 GiB | 6 × 100 GiB and 3 × 50 GiB |

- Kubernetes 1.25 or later; nodes in three zones if possible.
- A CSI storage class with SSD disks, preferably XFS, `reclaimPolicy: Retain`.
- A network plugin that enforces NetworkPolicy.
- Worker kernels outside 6.19 to 7.0.13 (check `kubectl get nodes -o wide`), with huge pages set up: see [PERFORMANCE_TUNING.md](PERFORMANCE_TUNING.md).
- On your machine: `kubectl`, `openssl`, and this `k8s` folder.

Set the storage class and sizes **before** the first deployment, in the overlay's `kustomization.yaml`; volume settings cannot be changed afterwards.

## Part A: replica set

Run from the `k8s` folder. Each script shows the Kubernetes context and asks you to type it.

**1. Certificates.** Choose a CA passphrase of 12 or more characters.

```bash
./scripts/01-generate-certs.sh
```

Move `certs/ca-private/` to offline storage.

**2. Namespace, TLS secret and passwords.**

```bash
./scripts/02-create-secrets.sh
```

**3. Deploy.** Add `test` for small settings on a test cluster.

```bash
./scripts/03-deploy.sh
```

**4. Form the replica set and create users.**

```bash
./scripts/04-init-replica-set.sh
```

**5. Verify.**

```bash
./scripts/05-verify.sh
```

**6. Test failover.**

```bash
./scripts/failover-test.sh
```

## Part B: sharded cluster

![Sharded cluster](architecture-sharded.png)

**1. Certificates.**

```bash
./sharded/scripts/01-generate-certs.sh
```

Move `sharded/certs/ca-private/` to offline storage.

**2. Namespace and secrets.**

```bash
./sharded/scripts/02-create-secrets.sh
```

**3. Deploy.** Add `test` for a test cluster (about 12 GiB free).

```bash
./sharded/scripts/03-deploy.sh
```

The router pods stay unready until step 4; that is expected.

**4. Initiate the config set and shards.**

```bash
./sharded/scripts/04-init-replica-sets.sh
```

**5. Create users, add shards, set the balancer window** (01:00 to 05:00 UTC; change with `BALANCER_START` and `BALANCER_STOP`).

```bash
./sharded/scripts/05-init-cluster.sh
```

**6. Verify and test failover of each set.**

```bash
./sharded/scripts/06-verify.sh
```

```bash
./sharded/scripts/failover-test.sh shard1
```

**7. Shard your collections.** Nothing is sharded until you do:

```bash
kubectl -n mongodb-sharded exec -it mongos-0 -c mongos -- mongosh "mongodb://127.0.0.1:27017/admin" -u admin --tls --tlsCAFile /etc/mongodb/tls/ca.crt
```

```text
sh.shardCollection("appdb.orders", { customerId: "hashed" })
```

## Connect applications (both)

Applications run inside the same Kubernetes cluster. Label their namespace:

```bash
kubectl label namespace YOUR_APP_NAMESPACE mongodb-access=true
```

| Cluster | Connection string |
| --- | --- |
| Replica set | `mongodb://app_user:PASSWORD@mongodb-0.mongodb-svc.mongodb.svc.cluster.local:27017,mongodb-1.mongodb-svc.mongodb.svc.cluster.local:27017,mongodb-2.mongodb-svc.mongodb.svc.cluster.local:27017/appdb?replicaSet=rs-prod&tls=true&authSource=appdb` |
| Sharded | `mongodb://app_user:PASSWORD@mongos-0.mongos-svc.mongodb-sharded.svc.cluster.local:27017,mongos-1.mongos-svc.mongodb-sharded.svc.cluster.local:27017/appdb?tls=true&authSource=appdb` |

Give the application `ca.crt` (`tlsCAFile=`) and the password from the `mongodb-users` secret. For sharded clusters, prefer listing both router pods (`mongos-0.mongos-svc.mongodb-sharded.svc.cluster.local:27017,mongos-1.mongos-svc.mongodb-sharded.svc.cluster.local:27017`): drivers must keep a cursor or transaction on one router, which a load-balanced Service does not guarantee.

## Next steps

1. Turn on continuous backup: [BACKUP_AND_RECOVERY.md](BACKUP_AND_RECOVERY.md).
2. Copy the CA keys and the passwords to a vault.
3. Connect failed CronJobs to your alerting.

**Never delete the namespace** unless you mean to destroy the passwords, claims and possibly the data.
