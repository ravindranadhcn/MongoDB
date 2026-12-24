# Troubleshooting MongoDB on Kubernetes

Set the namespace first: `mongodb` (replica set or converted) or `mongodb-sharded`.

```bash
export NS=mongodb
```

## Rules

- Find out what is broken before changing anything.
- Change one thing at a time.
- **Never delete the namespace or a data claim** to "fix" something.

## First checks

```bash
kubectl -n $NS get pods,pvc,jobs -o wide
```

```bash
kubectl -n $NS describe pod POD
```

```bash
kubectl -n $NS logs POD -c mongod --tail=100
```

```bash
kubectl -n $NS logs POD -c mongod --previous
```

```bash
kubectl -n $NS get events --sort-by=.lastTimestamp | tail -30
```

Open a shell (port 27017, shards 27018, config 27019; routers use container `mongos`):

```bash
kubectl -n $NS exec -it POD -c mongod -- mongosh "mongodb://127.0.0.1:27017/admin?directConnection=true" -u admin --tls --tlsCAFile /etc/mongodb/tls/ca.crt
```

## Pod problems

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Pending` | Not enough CPU or memory, or anti-affinity: no free node | `describe pod`; add nodes. Test clusters: use the `test` overlay |
| `Pending`, volume message | Claim not bound, or volume in another zone | Check the storage class; add a node in the volume's zone |
| `Init:Error` | Certificate for this pod missing from `mongodb-tls` | Rerun the certificate and secret scripts |
| `CrashLoopBackOff` | Config error, bad certificate, kernel 6.19 to 7.0.13 | Read `logs --previous` |
| `OOMKilled` | Limit too low | Raise memory request and limit; do not set the cache above its default |
| Routers never ready | Config set not initiated or without a primary | Run `04-init-replica-sets.sh`; check `cfg` pods |
| Not `Ready` for hours | Initial sync or recovery | Check `rs.status()`; wait |

## Replica set problems

- **No primary:** get a majority of pods running. `rs.status()` shows who is unreachable. Check NetworkPolicy and DNS. Force reconfiguration only when members are permanently lost.
- **Lag:** `rs.printSecondaryReplicationInfo()`. Check the node's disk and CPU, and volume IOPS limits.
- **Member too stale** (oplog gap): confirm the other two are healthy, then delete that member's claim and pod so it syncs again. Check the pod name twice.

```bash
kubectl -n $NS delete pvc data-POD --wait=false
```

```bash
kubectl -n $NS delete pod POD
```

## Disk full

Expand the claim (the storage class needs `allowVolumeExpansion: true`), one at a time:

```bash
kubectl -n $NS patch pvc data-POD -p '{"spec":{"resources":{"requests":{"storage":"200Gi"}}}}'
```

The StatefulSet template keeps the old size; note it for new members. Alert at 75% (`kubectl exec POD -c mongod -- df -h /data/db`).

## Connections and TLS

- From an application: is its namespace labelled `mongodb-access=true`? Sharded: connect to the routers, not data pods.
- Check a certificate: `openssl x509 -in certs/mongodb-0.pem -noout -enddate -ext subjectAltName`
- Expired certificates: renew (see the README), then restart sets one at a time.
- Login failures: check `authSource` (`appdb` for the application user, `admin` for others). Sharded application users are created through routers.
- Too many connections: `db.serverStatus().connections`; reduce driver pools.

## Slow

1. `kubectl top pod -n $NS` and CPU throttling: the kit sets CPU limits; raise them if throttled.
2. Slow queries: `kubectl -n $NS logs POD -c mongod | grep "Slow query" | tail`. `COLLSCAN` means a missing index.
3. Sharded: `explain()` queries that hit every shard; check the balancer window.

See [PERFORMANCE_TUNING.md](PERFORMANCE_TUNING.md).

## Sharded cluster

- **Not balancing:** `sh.getBalancerState()`, `db.adminCommand({ balancerStatus: 1 })`; check the window (01:00 to 05:00 UTC).
- **Hot shard:** `db.coll.getShardDistribution()`; usually the shard key.
- **Stale routing:** `db.adminCommand({ flushRouterConfig: 1 })` or restart one router.
- **Writes hang after a backup or restore:** `db.getSiblingDB("admin").fsyncUnlock()`; make sure routers are scaled to 2 and the balancer is started.

## Maintenance

Drain nodes one at a time; the disruption budgets allow one member per set. Check all pods are `Ready` before the next node.

## Backup

`./backup/scripts/pbm.sh MODE status` and `logs`; `kubectl -n $NS logs POD -c pbm-agent`. Common causes: expired storage keys, blocked egress, missing `pbm` user. After a gap in the stream take a new backup.

## Escalate when

More than one member of a set has damaged data, metadata looks wrong, or a crash repeats. Collect pod logs, `rs.status()`, `sh.status()` and events first.
