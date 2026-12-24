# Replica set or sharded cluster on Kubernetes: questions and answers

## The short answer

Use a replica set until one pod on the largest practical node can no longer hold your data or keep up with writes.

| | Replica set | Sharded cluster |
| --- | --- | --- |
| Pros | Simple, small, every feature behaves normally, easy point-in-time recovery | Writes and storage grow with shards; a failure affects part of the data |
| Cons | One primary takes all writes; every member holds everything | 11+ pods, shard key decisions, extra hop, query limits, harder backup and upgrades |
| Requested in these kits | 3 pods, 6 CPU, 24 GiB | 11 pods, 17 CPU, 64 GiB |

## Architecture and availability

**What is added by sharding?** Router pods (`mongos`) and a config server StatefulSet.

**How do applications connect?** Replica set: to all three pods with `replicaSet=rs-prod`. Sharded: to the routers, without `replicaSet`.

**Does adding replicas scale writes?** No. Changing `replicas` alone does not even add members. Writes scale only by adding shards.

**Is sharded more available?** Not by itself.

| Failure | Replica set | Sharded |
| --- | --- | --- |
| One pod | Election if primary; seconds | Same, for that shard's data only |
| One node | One member lost | At most one member of each set on it |
| Two members of one set | Read-only | That shard read-only |
| Config server majority | n/a | No balancing or schema changes |

**What does Kubernetes add?** Pods are restarted automatically, but a volume stays in its zone: if a zone is lost, its members wait for it to return.

## Queries and data

**Do queries need to change?** They run, but queries without the shard key go to every shard.

**Unique indexes?** Enforced across shards only when they are, or start with, the shard key.

**Single-document updates without the shard key?** Include the shard key or `_id`; MongoDB's pages disagree on the exceptions.

**Transactions?** Work in both; across shards they cost more and need `snapshot` read concern for one consistent view.

**Aggregations?** `$out` cannot write to a sharded collection; `$merge` must match on the full shard key.

**Counts?** Use `countDocuments()`; plain `count()` may include orphaned documents.

**Not available when sharded?** Sharded capped collections. Percona Backup also does not support sharded time series.

## Operations

**Upgrades?** Replica set: one rolling restart. Sharded: stop the balancer, then config servers, shards, routers.

**Backup?** Both use Percona Backup here; a sharded restore also stops the routers and balancer.

**Adding capacity?** Replica set: larger pods and volumes (`allowVolumeExpansion`). Sharded: also add a shard: copy `shard2.yaml` and its config as `shard3`, add it to the kustomization, `SHARDS` and the certificates.

**Network policy?** Sharded: only routers accept applications.

## Choosing and changing

**When to shard?** Data or writes outgrow one pod, the working set no longer fits, or data must be placed by region.

**When not to?** Growth fits one node for years, you need simple recovery, or the team is small.

**Can I convert later?** Yes, in place: [CONVERT_TO_SHARDED.md](CONVERT_TO_SHARDED.md). Going back has no documented direct path.

**Identical in both?** Document model, drivers, 16 MB limit, TLS, authentication, replication inside each set.

Sources: MongoDB manual pages on sharded cluster restrictions, transactions, unique indexes and config servers, read on 2026-12-23. Not every command option was compared.
