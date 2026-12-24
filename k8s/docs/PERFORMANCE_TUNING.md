# Performance tuning MongoDB on Kubernetes

Measure first, change one thing, compare. Indexes and query design give the largest gains.

## Worker node settings

Pods share the node's kernel, so set these on the **nodes**, preferably through your platform's node configuration on a dedicated node pool.

| Setting | Value |
| --- | --- |
| Transparent huge pages `enabled` / `defrag` | `always` / `defer+madvise` |
| `khugepaged/max_ptes_none` | `0` |
| `vm.swappiness` | `1` |
| `vm.overcommit_memory` | `1` |
| `vm.zone_reclaim_mode` | `0` |
| `vm.max_map_count` | `262144` |
| Readahead | 16 KB (32 sectors) |
| I/O scheduler | `none` for SSD and virtual disks; `mq-deadline` for spinning disks |
| Kernel | outside 6.19 to 7.0.13 |

If the platform cannot set them, use the privileged DaemonSet, after reading it:

```bash
kubectl label node NODE mongodb-node=true
```

```bash
kubectl apply -f optional/node-tuning-daemonset.yaml
```

It changes scheduler and readahead on every non-rotational disk of the labelled node. Cloud virtual disks sometimes report themselves as rotational; it leaves their scheduler unchanged.

**TCP keepalive** is per pod, not per node. On Kubernetes 1.29 or later, add to each StatefulSet's pod `securityContext`:

```yaml
sysctls:
  - { name: net.ipv4.tcp_keepalive_time, value: "120" }
```

## Pods

- Memory request equal to limit (as shipped). MongoDB sizes its cache from the limit: 50% of (limit minus 1 GiB).
- Watch CPU throttling; raise or remove CPU limits if latency spikes.
- Dedicated, tainted node pool for data pods; keep the anti-affinity.
- `kubectl top pod` and your metrics stack; add a MongoDB exporter for database metrics.

## Storage

SSD with XFS, `noatime` (a `mountOptions` entry in the storage class). Check the volume's IOPS and throughput limits: they are the usual hidden bottleneck.

## MongoDB settings

Keep the defaults unless measured. Useful ones in `base/files/mongod.conf` (or `sharded/base/files/*.conf`):

```yaml
storage:
  wiredTiger:
    collectionConfig:
      blockCompressor: zstd   # new collections only
net:
  compression:
    compressors: snappy,zstd,zlib
```

Keep `majority` write concern. Applying a config change restarts pods one at a time.

## Schema, queries, applications

- Compound indexes in equality, sort, range order; drop unused ones (`$indexStats`, hide first).
- Return only needed fields; page by range, not large `skip`.
- Reuse one client per process; size `maxPoolSize`; use bulk writes and `maxTimeMS`.

## Sharded

A good shard key matters most. Use hashed keys to spread inserts, avoid queries that hit every shard, balance off-peak, run enough routers, and size shards alike.

## Verify

```bash
kubectl -n mongodb exec mongodb-0 -c mongod -- cat /sys/kernel/mm/transparent_hugepage/enabled /proc/sys/vm/swappiness
```

`serverStatus().tcmalloc.usingPerCPUCaches` should be `true`. The kit sets `glibc.pthread.rseq=0` so that MongoDB's memory allocator can use them; if the value is `false`, check the node kernel is 4.18 or later.
