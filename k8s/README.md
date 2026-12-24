# MongoDB on Kubernetes

| Folder | What it holds |
| --- | --- |
| `base/`, `overlays/`, `scripts/` | 3-member replica set (this page) |
| `sharded/` | Sharded cluster from zero: 2 routers, 3 config servers, 2 shards |
| `convert/` | Convert the replica set to a sharded cluster in place |
| `backup/` | Continuous backup and point-in-time recovery for both |
| `optional/` | Storage class and worker node tuning |
| `docs/` | The documents below |

- [Step-by-step installation](docs/INSTALLATION_GUIDE.md) (both cluster types)
- [Convert to sharded](docs/CONVERT_TO_SHARDED.md)
- [Replica set or sharded: questions and answers](docs/REPLICASET_VS_SHARDED_QA.md)
- [Backup and recovery](docs/BACKUP_AND_RECOVERY.md)
- [Troubleshooting](docs/TROUBLESHOOTING.md)
- [Performance tuning](docs/PERFORMANCE_TUNING.md)

> Nothing here has been applied to a real cluster. Rehearse on a test cluster first.

**Sharded certificate renewal:** `sharded/scripts/01-generate-certs.sh --renew`, `02-create-secrets.sh`, then `kubectl -n mongodb-sharded rollout restart statefulset/cfg`, and the same for `shard1`, `shard2` and `mongos`, waiting for each.

## Replica set

MongoDB Community 9.0.9 as a StatefulSet, with TLS, X.509 member authentication, health checks and nightly backups. The VM version of this setup is in [../VM](../VM/).

![Architecture](docs/architecture-diagram.png)

Any pod can be the primary. The diagram shows `mongodb-1`; straight after installation it is `mongodb-0`.

> **Test status.** These manifests have **not** been applied to a Kubernetes cluster. The Kustomize build, script syntax, certificates and embedded JavaScript were checked on a Mac, and the scripts ran against a stand-in for `kubectl`. Deploy to a test cluster first.

## Why plain manifests and not an operator

MongoDB's old Community Operator is end-of-life. Its replacement, [MongoDB Controllers for Kubernetes](https://github.com/mongodb/mongodb-kubernetes), is the recommended route if you want automated scaling and upgrades, but the documentation pages checked for this kit did not state that it supports MongoDB 9.0 server. Check that before choosing it.

## Requirements

- Kubernetes 1.25 or later, with **at least 3 worker nodes** that each have 2 CPUs and 8 GiB free, ideally in 3 zones
- Worker CPUs with AVX (x86_64) or ARMv8.2-A, and a kernel outside 6.19 to 7.0.13 (MongoDB can crash on those)
- A CSI storage class with SSD disks, preferably XFS, with `reclaimPolicy: Retain`
- A network plugin that enforces NetworkPolicy
- On your machine: `kubectl` and `openssl`

## Before deploying

1. **Storage.** Without changes, the cluster's default storage class is used. To choose one, see [optional/storageclass-aws-xfs.yaml](optional/storageclass-aws-xfs.yaml) and the example in [overlays/production/kustomization.yaml](overlays/production/kustomization.yaml). The class cannot be changed after the first deployment.
2. **Size.** Defaults are 2 CPU, 8 GiB, 100 GiB of data and 200 GiB of backups. Change them in `base/` or in the production overlay.
3. **Worker kernel settings.** MongoDB 8.0+ wants transparent huge pages on. Set this through your platform's node configuration. If it has none, [optional/node-tuning-daemonset.yaml](optional/node-tuning-daemonset.yaml) does it with a privileged DaemonSet; read it first.

## Deploy

Run from this `k8s` folder. Each script shows the current Kubernetes context and asks you to confirm it.

```bash
./scripts/01-generate-certs.sh
```

```bash
./scripts/02-create-secrets.sh
```

```bash
./scripts/03-deploy.sh
```

```bash
./scripts/04-init-replica-set.sh
```

```bash
./scripts/05-verify.sh
```

After step 1, move `certs/ca-private/` to offline storage.

**Test cluster (kind, minikube):** use `./scripts/03-deploy.sh test`. It lowers CPU, memory and disk, and lets all pods share one node, so the last check in step 5 fails there.

## Connect an application

Applications must run **inside the same Kubernetes cluster**. Allow their namespace through the network policy:

```bash
kubectl label namespace YOUR_APP_NAMESPACE mongodb-access=true
```

Connection string:

```text
mongodb://app_user:PASSWORD@mongodb-0.mongodb-svc.mongodb.svc.cluster.local:27017,mongodb-1.mongodb-svc.mongodb.svc.cluster.local:27017,mongodb-2.mongodb-svc.mongodb.svc.cluster.local:27017/appdb?replicaSet=rs-prod&tls=true&tlsCAFile=/path/to/ca.crt&authSource=appdb&retryWrites=true&w=majority
```

The application needs `certs/ca.crt` and the password, stored as a Secret in its own namespace. To read the password:

```bash
kubectl -n mongodb get secret mongodb-users -o jsonpath='{.data.APP_PASSWORD}' | base64 --decode
```

Access from outside the cluster needs one load balancer per member, DNS names, and certificates that include those names (replica set horizons). This kit does not set that up.

## Operate

**Health.** A job runs every 5 minutes and fails when a member is down or lags 60 s or more. Connect these failures to your alerting; nothing is sent by itself.

```bash
kubectl -n mongodb get pods,jobs
```

**Failover test.** Do this before go-live, with the application running.

```bash
./scripts/failover-test.sh
```

**Backups** run at 02:00 (cluster time) to the `mongodb-backup` volume and are kept 7 days. That volume is **inside the same cluster**: copy backups elsewhere, or use volume snapshots. Up to 24 hours of changes can be lost. To back up now:

```bash
kubectl -n mongodb create job --from=cronjob/mongodb-backup backup-now
```

**Restore.** List the files, then restore next to the live data to check them:

```bash
./scripts/restore.sh --list
```

```bash
./scripts/restore.sh FILE.archive.gz --ns 'appdb.*' --to 'appdb_check.*'
```

**Patch upgrade.** Back up, change every `mongo:9.0.9` in `base/` and `scripts/restore.sh`, then run `03-deploy.sh`. Pods restart one at a time.

**Renew certificates** (every 825 days, with the CA key restored): run `01-generate-certs.sh --renew`, then `02-create-secrets.sh`, then:

```bash
kubectl -n mongodb rollout restart statefulset/mongodb
```

## Cautions

- **Deleting the `mongodb` namespace deletes the passwords, the claims and, unless the storage class retains them, the data.** `kubectl delete -k` leaves the namespace, but removes the backup claim.
- Keep `replicas: 3`. Changing it alone does not add or remove replica set members.
- Keep your own copy of the `mongodb-users` passwords in a vault. Kubernetes Secrets are only base64-encoded unless the cluster encrypts them at rest.
