# MongoDB 3-node replica set for production

## Install by operating system

Self-contained scripts and a guide for each combination:

| | Ubuntu | Red Hat family |
| --- | --- | --- |
| 3-node replica set | [ubuntu/replica-set](ubuntu/replica-set/README.md) | [redhat/replica-set](redhat/replica-set/README.md) |
| Sharded cluster | [ubuntu/sharded-cluster](ubuntu/sharded-cluster/README.md) | [redhat/sharded-cluster](redhat/sharded-cluster/README.md) |

The `scripts/` folder beside this file is the earlier version that handles both systems.

Scripts, architecture diagram and instructions for a MongoDB Community 9.0.9 replica set on three Linux VMs.

![Architecture](docs/architecture-diagram.png)

**Start here:** [docs/INSTALLATION_GUIDE.md](docs/INSTALLATION_GUIDE.md) (also as [PDF](docs/INSTALLATION_GUIDE.pdf)). After go-live: [docs/OPERATIONS_RUNBOOK.md](docs/OPERATIONS_RUNBOOK.md).

> **Test status.** These scripts have not yet been run against live Linux VMs. Certificates, node-to-node TLS, kit distribution, the generated `mongod.conf` syntax and the script logic were tested on a Mac, partly with stand-ins for MongoDB. Run the whole procedure on three test VMs before using it in production.

| Step | Script | Run on |
|---|---|---|
| 1 | `scripts/01-generate-certs.sh` | Admin machine, once |
| 2 | `scripts/02-push-kit.sh` | Admin machine, once |
| 3 | `scripts/03-preflight.sh` | Every node |
| 4 | `scripts/04-prepare-os.sh` | Every node |
| 5 | `scripts/05-install-mongodb.sh` | Every node |
| 6 | `scripts/06-configure-mongod.sh` | Every node |
| 7 | `scripts/07-init-replica-set.sh` | Node 1, once |
| 8 | `scripts/08-install-ops.sh` | Every node |
| 9 | `scripts/09-verify-cluster.sh` | Node 1 |

Day-to-day tools in `scripts/ops/`: `health-check.sh`, `backup.sh`, `restore.sh`, `failover-test.sh`.
