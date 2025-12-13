# Technology Primer

A comprehensive guide to the technologies used in this PostgreSQL High Availability cluster. This document provides deep dives into each component for operators who want to understand how everything works together.

---

## Table of Contents

1. [PostgreSQL](#postgresql)
2. [Patroni](#patroni)
3. [etcd](#etcd)
4. [HAProxy](#haproxy)
5. [Keepalived](#keepalived)
6. [PgBouncer](#pgbouncer)
7. [pgBackRest](#pgbackrest)
8. [PMM (Percona Monitoring and Management)](#pmm-percona-monitoring-and-management)
9. [How Components Work Together](#how-components-work-together)
10. [Failure Scenarios](#failure-scenarios)

---

## PostgreSQL

### What Is It?

PostgreSQL is an advanced open-source relational database management system (RDBMS) with over 35 years of active development. It's known for its reliability, feature robustness, and standards compliance.

### Why Percona Distribution?

We use **Percona Distribution for PostgreSQL** which includes:
- PostgreSQL core with performance enhancements
- pg_stat_monitor for better query performance analysis
- pg_audit for compliance auditing
- pgBackRest for enterprise backup
- Patroni for high availability
- HAProxy for connection routing

All components are tested and validated to work together.

### Key Concepts

#### Primary and Replica Architecture

```
┌─────────────────┐
│    Primary      │  Accepts reads AND writes
│    (pg1)        │  Source of truth
└────────┬────────┘
         │ Streaming Replication (WAL)
    ┌────┴────┐
    │         │
┌───┴───┐ ┌───┴───┐
│Replica│ │Replica│  Accept reads only
│ (pg2) │ │ (pg3) │  Receive replicated data
└───────┘ └───────┘
```

- **Primary (Leader)**: The only node that accepts write operations. All changes originate here.
- **Replica (Standby)**: Receives replicated changes from the primary. Can serve read-only queries.

#### Write-Ahead Log (WAL)

WAL is the foundation of PostgreSQL's durability and replication:

1. Before any change is made to data files, it's first written to the WAL
2. WAL records are shipped to replicas for streaming replication
3. WAL enables point-in-time recovery (PITR)
4. WAL files are archived by pgBackRest for backup

```
Transaction → WAL Buffer → WAL Files → Data Files
                  │
                  └→ Replicas (streaming)
                  └→ Archive (pgBackRest)
```

#### Streaming Replication

PostgreSQL supports two replication modes:

| Mode | Description | Data Safety | Performance |
|------|-------------|-------------|-------------|
| **Asynchronous** | WAL shipped after commit | May lose recent transactions | Faster commits |
| **Synchronous** | WAL confirmed on replica before commit | Zero data loss | Slower commits |

In this setup, you can configure synchronous mode via Patroni:

```yaml
# group_vars/postgres_cluster.yml
patroni_dcs:
  synchronous_mode: true
  synchronous_mode_strict: true
  synchronous_node_count: 1
```

#### Connection Limits

Each PostgreSQL connection uses:
- ~10MB of memory for the backend process
- File descriptors
- CPU for process scheduling

Default `max_connections` is typically 100-200. With thousands of application connections, you need connection pooling (PgBouncer).

### PostgreSQL in This Setup

- **Version**: PostgreSQL 18 (Percona Distribution)
- **Data Directory**: `/var/lib/postgresql/18/main`
- **Config**: Managed by Patroni at `/etc/patroni/patroni.yml`
- **Port**: 5432 (standard)
- **Logs**: `/var/log/postgresql/postgresql-18-main.log`

### Essential Commands

```bash
# Check if PostgreSQL is accepting connections
pg_isready -h localhost -p 5432

# Connect as superuser
sudo -u postgres psql

# Check replication status (on primary)
psql -c "SELECT * FROM pg_stat_replication;"

# Check recovery status (on replica)
psql -c "SELECT pg_is_in_recovery();"

# Check current WAL position
psql -c "SELECT pg_current_wal_lsn();"
```

---

## Patroni

### What Is It?

Patroni is a cluster manager for PostgreSQL that provides automatic failover, configuration management, and a REST API for health checks. It's the "brain" that coordinates the cluster.

### Why Do We Need It?

PostgreSQL itself doesn't know how to:
- Elect a new primary when the current one fails
- Prevent split-brain scenarios
- Coordinate configuration changes across nodes
- Report node health to load balancers

Patroni solves all of these problems.

### How It Works

#### Leader Election

1. Patroni instances compete for a "leader key" in etcd
2. Only the holder of the leader key runs PostgreSQL as primary
3. The leader must periodically renew the key (TTL)
4. If the leader fails to renew, others can take over

```
┌──────────────────────────────────────────────────────────────┐
│                           etcd                               │
│  ┌────────────────────────────────────────────────────────┐  │
│  │  /service/postgres_ha_cluster/leader = "pg1"          │  │
│  │  TTL: 30 seconds                                      │  │
│  └────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────┘
         ▲                    ▲                    ▲
         │                    │                    │
    ┌────┴────┐          ┌────┴────┐          ┌────┴────┐
    │ Patroni │          │ Patroni │          │ Patroni │
    │  (pg1)  │          │  (pg2)  │          │  (pg3)  │
    │ LEADER  │          │ REPLICA │          │ REPLICA │
    └─────────┘          └─────────┘          └─────────┘
```

#### Automatic Failover Process

When the primary fails:

1. Leader key expires in etcd (30s TTL)
2. Replicas check their eligibility:
   - Replication lag within `maximum_lag_on_failover`
   - Node not excluded from promotion
3. Eligible replicas race to acquire the leader key
4. Winner promotes itself to primary
5. Other replicas reconfigure to follow new primary
6. Total failover time: typically 15-30 seconds

#### REST API

Patroni exposes HTTP endpoints that HAProxy uses for routing:

| Endpoint | Returns 200 When | Use Case |
|----------|------------------|----------|
| `/primary` | Node is the primary | Route writes |
| `/replica` | Node is a replica | Route reads |
| `/leader` | Node holds leader key | Health check |
| `/health` | PostgreSQL is running | General health |
| `/patroni` | Always | Get full status |

Example responses:

```bash
# Primary node
$ curl -s http://pg1:8008/primary
{"state": "running", "role": "master", ...}  # 200 OK

# Replica node
$ curl -s http://pg2:8008/primary
{"state": "running", "role": "replica", ...}  # 503 Service Unavailable
```

### Patroni Configuration

Key settings in `/etc/patroni/patroni.yml`:

```yaml
# Timing (affects failover speed)
ttl: 30                    # Leader key TTL
loop_wait: 10              # Patroni loop interval
retry_timeout: 10          # Retry failed operations
maximum_lag_on_failover: 1048576  # Max lag for promotion (1MB)

# Synchronous replication
synchronous_mode: true     # Enable sync replication
synchronous_mode_strict: true  # No writes without sync replica
synchronous_node_count: 1  # Number of sync replicas required
```

### Essential Commands

```bash
# List cluster members
patronictl -c /etc/patroni/patroni.yml list

# Perform planned switchover
patronictl -c /etc/patroni/patroni.yml switchover

# Reinitialize a failed replica
patronictl -c /etc/patroni/patroni.yml reinit postgres_ha_cluster pg2

# Edit cluster configuration
patronictl -c /etc/patroni/patroni.yml edit-config

# Pause automatic failover (maintenance mode)
patronictl -c /etc/patroni/patroni.yml pause

# Resume automatic failover
patronictl -c /etc/patroni/patroni.yml resume

# Check Patroni REST API
curl -s http://localhost:8008/patroni | jq
```

---

## etcd

### What Is It?

etcd is a distributed, strongly consistent key-value store used for shared configuration and service discovery. It uses the Raft consensus algorithm to ensure all nodes agree on the current state.

### Why Do We Need It?

Patroni needs a reliable "source of truth" that all nodes can access:
- **Leader election**: Only one node can be primary
- **Configuration storage**: Cluster settings shared across nodes
- **Distributed consensus**: Decisions survive node failures

Without etcd (or similar), you'd have split-brain scenarios where multiple nodes think they're the primary.

### Why Dedicated Nodes?

We run etcd on separate servers from PostgreSQL because:

1. **I/O Isolation**: etcd is sensitive to disk latency; PostgreSQL's heavy writes could affect etcd's performance
2. **Failure Independence**: If a PostgreSQL server fails, it shouldn't take down the consensus cluster
3. **Resource Contention**: etcd needs consistent, predictable performance
4. **Independent Scaling**: Can scale etcd cluster separately from database nodes

### How It Works

#### Raft Consensus

etcd uses Raft to ensure consistency:

1. One node is elected leader; handles all writes
2. Leader replicates writes to followers
3. Write is committed when majority (quorum) acknowledges
4. If leader fails, followers elect a new leader

```
                    ┌─────────────┐
                    │   Leader    │
                    │   (etcd1)   │
                    └──────┬──────┘
                           │
              ┌────────────┼────────────┐
              │            │            │
              ▼            ▼            ▼
         ┌────────┐   ┌────────┐   ┌────────┐
         │Follower│   │Follower│   │   ...  │
         │(etcd2) │   │(etcd3) │   │        │
         └────────┘   └────────┘   └────────┘
```

#### Quorum and Fault Tolerance

| Cluster Size | Quorum | Fault Tolerance |
|--------------|--------|-----------------|
| 3 nodes | 2 | 1 node failure |
| 5 nodes | 3 | 2 node failures |
| 7 nodes | 4 | 3 node failures |

**Important**: Always use odd numbers to avoid tie situations.

#### Why 3 or 5 Nodes?

- **3 nodes**: Minimum for high availability. Loses quorum with 2 failures.
- **5 nodes**: Recommended for production. Survives 2 failures.
- **7+ nodes**: Diminishing returns; consensus overhead increases.

### etcd in This Setup

- **Ports**:
  - 2379: Client communication (Patroni connects here)
  - 2380: Peer communication (etcd nodes only)
- **TLS**: Enabled for both peer and client connections
- **Data Directory**: `/var/lib/etcd`
- **Configuration**: `/etc/etcd/etcd.conf.yaml`

### Key Data Stored

```bash
# List all Patroni data in etcd
etcdctl get /service/postgres_ha_cluster --prefix --keys-only

# Common keys:
# /service/postgres_ha_cluster/leader     - Current leader
# /service/postgres_ha_cluster/members/   - Registered members
# /service/postgres_ha_cluster/config     - Cluster configuration
# /service/postgres_ha_cluster/optime/    - Replication positions
```

### Essential Commands

```bash
# Load environment (sets endpoints, TLS certs)
source /etc/profile.d/etcdctl.sh

# Check cluster health
etcdctl endpoint health --cluster

# Check cluster status
etcdctl endpoint status --cluster -w table

# List members
etcdctl member list -w table

# Get a key
etcdctl get /service/postgres_ha_cluster/leader

# Watch for changes
etcdctl watch /service/postgres_ha_cluster/leader
```

### Performance Requirements

etcd has strict requirements:

| Metric | Requirement | Impact If Not Met |
|--------|-------------|-------------------|
| Disk latency | <10ms (SSD recommended) | Elections timeout, cluster instability |
| Network latency | <10ms between nodes | Slow consensus, timeouts |
| Clock skew | <1 second | Certificate issues, leader election problems |

---

## HAProxy

### What Is It?

HAProxy is a high-performance TCP/HTTP load balancer. It sits between your applications and the PostgreSQL cluster, routing connections to the appropriate backend.

### Why Do We Need It?

Applications need a single, stable endpoint to connect to. Without HAProxy:
- Applications would need logic to discover the current primary
- Applications would need to handle failover themselves
- Read scaling would be difficult to implement

With HAProxy:
- Single endpoint for writes (port 5432)
- Single endpoint for read-only queries (port 5433)
- Automatic failover detection via health checks

### How It Works

#### Request Flow

```
Application
    │
    │ Connect to VIP:5432
    ▼
┌─────────────────────────────────────────┐
│              HAProxy                     │
│  ┌─────────────────────────────────────┐ │
│  │ Backend: postgres_primary           │ │
│  │ Health check: GET /primary → 200    │ │
│  │                                     │ │
│  │ pg1 ──► UP (primary)                │ │
│  │ pg2 ──► DOWN (replica)              │ │
│  │ pg3 ──► DOWN (replica)              │ │
│  └─────────────────────────────────────┘ │
└─────────────────────────────────────────┘
    │
    │ Forward to pg1:5432
    ▼
┌─────────────────┐
│   PostgreSQL    │
│     (pg1)       │
└─────────────────┘
```

#### Health Checks

HAProxy queries Patroni's REST API every few seconds:

```
HAProxy → GET http://pg1:8008/primary → 200 OK (is primary)
HAProxy → GET http://pg2:8008/primary → 503 (is replica)
HAProxy → GET http://pg3:8008/primary → 503 (is replica)

Result: Route writes to pg1 only
```

For read-only traffic (port 5433):

```
HAProxy → GET http://pg1:8008/replica → 503 (is primary)
HAProxy → GET http://pg2:8008/replica → 200 OK (is replica)
HAProxy → GET http://pg3:8008/replica → 200 OK (is replica)

Result: Load balance reads across pg2 and pg3
```

### HAProxy Configuration

Key sections in `/etc/haproxy/haproxy.cfg`:

```haproxy
# Primary backend (read-write)
backend postgres_primary
    mode tcp
    option httpchk GET /primary
    http-check expect status 200
    default-server inter 3s fall 3 rise 2
    server pg1 10.0.2.1:5432 check port 8008
    server pg2 10.0.2.2:5432 check port 8008
    server pg3 10.0.2.3:5432 check port 8008

# Replica backend (read-only)
backend postgres_replicas
    mode tcp
    balance roundrobin
    option httpchk GET /replica
    http-check expect status 200
    default-server inter 3s fall 3 rise 2
    server pg1 10.0.2.1:5432 check port 8008
    server pg2 10.0.2.2:5432 check port 8008
    server pg3 10.0.2.3:5432 check port 8008
```

Key parameters:
- `inter 3s`: Check every 3 seconds
- `fall 3`: Mark down after 3 consecutive failures
- `rise 2`: Mark up after 2 consecutive successes

### Stats Dashboard

HAProxy provides a web dashboard at port 7000:

```
http://<haproxy-ip>:7000/stats
```

Shows:
- Backend health status (UP/DOWN)
- Connection counts
- Response times
- Error rates

### Essential Commands

```bash
# Check HAProxy status
systemctl status haproxy

# View backend status via socket
echo "show stat" | socat stdio /run/haproxy/admin.sock

# Disable a server (maintenance)
echo "disable server postgres_primary/pg1" | socat stdio /run/haproxy/admin.sock

# Enable a server
echo "enable server postgres_primary/pg1" | socat stdio /run/haproxy/admin.sock

# View current connections
echo "show sess" | socat stdio /run/haproxy/admin.sock
```

---

## Keepalived

### What Is It?

Keepalived provides high availability for Linux systems using VRRP (Virtual Router Redundancy Protocol). It manages a floating Virtual IP (VIP) that automatically moves between servers.

### Why Do We Need It?

With two HAProxy servers:
- Applications need one IP address to connect to
- If HAProxy1 fails, connections should automatically go to HAProxy2
- No DNS changes or application reconfiguration needed

### How It Works

#### VRRP Protocol

1. Multiple servers share a Virtual IP address
2. One is MASTER (holds the VIP), others are BACKUP
3. MASTER sends periodic "I'm alive" advertisements
4. If BACKUP stops receiving advertisements, it takes over

```
Normal Operation:
┌─────────────────┐     ┌─────────────────┐
│   HAProxy1      │     │   HAProxy2      │
│   MASTER        │     │   BACKUP        │
│   VIP: 10.0.0.1 │     │                 │
└────────┬────────┘     └─────────────────┘
         │
         │ VRRP Advertisements (every 1s)
         │
         └──────────────────────────────────►

Failover:
┌─────────────────┐     ┌─────────────────┐
│   HAProxy1      │     │   HAProxy2      │
│   (DOWN)        │     │   MASTER        │
│                 │     │   VIP: 10.0.0.1 │
└─────────────────┘     └─────────────────┘
```

#### Priority and Preemption

- **Priority**: Higher number = more likely to be MASTER (default: 100)
- **Preemption**: If original MASTER recovers, it reclaims VIP (can be disabled)

In this setup:
- HAProxy1: priority 110 (preferred MASTER)
- HAProxy2: priority 105 (BACKUP)

#### Health Checks

Keepalived runs a script to verify HAProxy is working:

```bash
# /etc/keepalived/check_haproxy.sh
# Returns 0 if HAProxy is healthy, 1 if not

# Check HAProxy process
pgrep haproxy > /dev/null || exit 1

# Check PostgreSQL backends are UP
backends=$(echo "show stat" | socat stdio /run/haproxy/admin.sock | grep postgres_primary | grep -c "UP")
[ "$backends" -ge 1 ] || exit 1

exit 0
```

If the health check fails, Keepalived reduces the node's priority, causing failover.

### Keepalived Configuration

```conf
# /etc/keepalived/keepalived.conf
vrrp_instance VI_1 {
    state MASTER                    # Initial state
    interface eth0                  # Network interface
    virtual_router_id 51           # Must be same on all nodes
    priority 110                    # Higher = preferred
    advert_int 1                    # Advertisement interval

    authentication {
        auth_type PASS
        auth_pass secret           # Max 8 characters
    }

    virtual_ipaddress {
        10.0.0.100/24              # The VIP
    }

    track_script {
        check_haproxy              # Health check script
    }
}
```

### Cloud Environments

In cloud environments (AWS, GCP, Azure), Keepalived may not work due to:
- Multicast restrictions
- IP address limitations
- Security group rules

**Alternative**: Use the cloud provider's load balancer:

```yaml
# group_vars/all.yml
use_keepalived: false
external_lb_address: "my-postgres-lb.elb.amazonaws.com"
```

### Essential Commands

```bash
# Check Keepalived status
systemctl status keepalived

# View current state
journalctl -u keepalived | grep -E "MASTER|BACKUP"

# Check which node has VIP
ip addr show | grep 10.0.0.100

# Force failover (lower priority temporarily)
# Edit /etc/keepalived/keepalived.conf, set priority to 50
systemctl reload keepalived
```

---

## PgBouncer

### What Is It?

PgBouncer is a lightweight connection pooler for PostgreSQL. It sits between applications and PostgreSQL, managing a pool of database connections.

### Why Do We Need It?

PostgreSQL creates a new process for each connection:
- Each process uses ~10MB RAM
- Process creation has overhead
- Limited by `max_connections`

With 1000 application connections:
- Without pooling: 1000 PostgreSQL processes, 10GB RAM
- With pooling: 20-50 PostgreSQL processes, 200-500MB RAM

### How It Works

```
Applications (1000 connections)
         │
         ▼
┌─────────────────────────────────────┐
│          PgBouncer                  │
│  ┌─────────────────────────────────┐│
│  │ Connection Pool                 ││
│  │ [conn1][conn2][conn3]...[conn50]││
│  └─────────────────────────────────┘│
└─────────────────────────────────────┘
         │
         ▼ (50 connections)
┌─────────────────────────────────────┐
│         PostgreSQL                  │
│    50 backend processes             │
└─────────────────────────────────────┘
```

### Pool Modes

| Mode | Connection Assignment | Use Case | Caveats |
|------|----------------------|----------|---------|
| **Session** | Per client session | Safest | Least efficient |
| **Transaction** | Per transaction | Most common | No session features |
| **Statement** | Per SQL statement | Maximum efficiency | Very limited |

**Transaction mode** is recommended for most applications:

```yaml
# group_vars/all.yml
pgbouncer_pool_mode: "transaction"
```

#### Session Mode Features Lost in Transaction Mode

These PostgreSQL features don't work in transaction mode:
- `SET` statements (e.g., `SET search_path`)
- Prepared statements (unless using protocol-level)
- `LISTEN/NOTIFY`
- Advisory locks held across transactions
- Temporary tables

### Configuration

Key settings in `/etc/pgbouncer/pgbouncer.ini`:

```ini
[databases]
* = host=127.0.0.1 port=5432

[pgbouncer]
listen_addr = *
listen_port = 6432
pool_mode = transaction
max_client_conn = 1000      # Max client connections
default_pool_size = 20      # Connections per user/database
min_pool_size = 5           # Minimum idle connections
reserve_pool_size = 5       # Extra connections if pool exhausted
reserve_pool_timeout = 3    # Wait time before using reserve
```

### PgBouncer Admin

Connect to the admin database for monitoring:

```bash
psql -h localhost -p 6432 -U postgres pgbouncer

# Useful commands:
SHOW POOLS;        # Connection pool status
SHOW CLIENTS;      # Client connections
SHOW SERVERS;      # Server connections
SHOW STATS;        # Statistics
SHOW CONFIG;       # Current configuration
PAUSE <db>;        # Pause a database
RESUME <db>;       # Resume a database
```

### Essential Commands

```bash
# Check PgBouncer status
systemctl status pgbouncer

# Test connection through PgBouncer
psql -h localhost -p 6432 -U myuser mydb

# View logs
journalctl -u pgbouncer -f

# Reload configuration
systemctl reload pgbouncer
```

---

## pgBackRest

### What Is It?

pgBackRest is a backup and restore solution designed specifically for PostgreSQL. It provides reliable backups, efficient storage, and point-in-time recovery.

### Why Do We Need It?

**Replication is NOT backup.**

If someone executes `DROP DATABASE`, that command replicates to all replicas. You need:
- Independent copies of data at different points in time
- Ability to restore to any moment (PITR)
- Off-site storage for disaster recovery

### How It Works

#### Backup Flow

```
┌─────────────────────────────────────────────────────────────┐
│                    PostgreSQL Primary                        │
│  ┌─────────────┐        ┌─────────────────────────────────┐ │
│  │  Data Files │        │ WAL Files (pg_wal)              │ │
│  │  (tables)   │        │ [000001][000002][000003]        │ │
│  └──────┬──────┘        └──────────────┬──────────────────┘ │
└─────────┼──────────────────────────────┼────────────────────┘
          │                              │
          │ Backup                       │ Archive
          │ (periodic)                   │ (continuous)
          ▼                              ▼
┌─────────────────────────────────────────────────────────────┐
│                    pgBackRest Repository                     │
│  ┌──────────────────────────────────────────────────────┐   │
│  │ Backup Set 1 (Full):     2024-01-01                  │   │
│  │ Backup Set 2 (Incr):     2024-01-02                  │   │
│  │ Backup Set 3 (Diff):     2024-01-07                  │   │
│  │ WAL Archive: 000001, 000002, ..., 000099             │   │
│  └──────────────────────────────────────────────────────┘   │
│  + Optional: S3/GCS/Azure Mirror                            │
└─────────────────────────────────────────────────────────────┘
```

#### Backup Types

| Type | Contents | Size | Restore Speed |
|------|----------|------|---------------|
| **Full** | Complete database copy | Largest | Fastest |
| **Differential** | Changes since last full | Medium | Medium |
| **Incremental** | Changes since any prior backup | Smallest | Slowest |

Recommended strategy:
- Weekly full backup
- Daily incremental backups
- Continuous WAL archiving

#### Point-in-Time Recovery (PITR)

Can restore to any moment:

```bash
# Restore to specific time
pgbackrest restore \
  --target="2024-01-15 14:30:00" \
  --target-action=promote

# Restore to specific transaction
pgbackrest restore \
  --target-xid="12345678" \
  --target-action=promote
```

### Communication Protocol

This setup uses **SSH protocol** for communication between PostgreSQL nodes and the backup server:

```
┌────────────────┐         SSH          ┌────────────────┐
│ PostgreSQL     │ ◄──────────────────► │ Backup Server  │
│ Node           │    (port 22)         │ (Repository)   │
└────────────────┘                      └────────────────┘
```

Why SSH:
- Simpler setup than TLS mode
- Uses existing SSH infrastructure
- Reliable authentication via keys

### Repository Structure

```
/var/lib/pgbackrest/
├── archive/
│   └── postgres_ha_cluster/
│       └── 18-1/                    # PostgreSQL version-catalog
│           ├── 0000000100000000/    # Timeline/segment
│           │   ├── 000000010000000000000001.gz
│           │   └── ...
│           └── ...
└── backup/
    └── postgres_ha_cluster/
        ├── 20240101-120000F/        # Full backup
        ├── 20240102-120000I/        # Incremental
        └── backup.manifest
```

### Essential Commands

```bash
# Check backup status
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster info

# Run full backup
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --type=full backup

# Run incremental backup
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --type=incr backup

# Verify backup integrity
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster verify

# Test WAL archiving
psql -c "SELECT pg_switch_wal();"

# Check archive status
psql -c "SELECT * FROM pg_stat_archiver;"

# Restore (STOPS PostgreSQL first!)
sudo systemctl stop patroni
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster restore
sudo systemctl start patroni
```

### Cloud Storage

pgBackRest supports multiple repositories:

```yaml
# group_vars/all.yml - AWS S3
pgbackrest_cloud_enabled: true
pgbackrest_s3_bucket: "my-pg-backups"
pgbackrest_s3_region: "us-east-1"

# GCS
pgbackrest_gcs_bucket: "my-pg-backups"

# Azure
pgbackrest_azure_container: "pg-backups"
```

---

## PMM (Percona Monitoring and Management)

### What Is It?

PMM is an open-source platform for managing and monitoring PostgreSQL, MySQL, and MongoDB database performance. It provides a centralized view of your database infrastructure with detailed metrics, query analytics, and alerting.

### Why Do We Need It?

Without proper monitoring:
- Performance problems go undetected until users complain
- Query bottlenecks are difficult to identify
- Capacity planning is guesswork
- Troubleshooting is slow and reactive

PMM provides:
- Real-time metrics dashboards (Grafana-based)
- Query Analytics (QAN) for slow query identification
- System metrics (CPU, memory, disk, network)
- PostgreSQL-specific metrics (connections, replication lag, buffer cache)
- Alerting capabilities
- Historical data for trend analysis

### Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                        PMM Server                                │
│                     (monitoring1:443)                            │
│  ┌──────────────────────────────────────────────────────────┐   │
│  │                    VictoriaMetrics                        │   │
│  │              (Time-series database)                       │   │
│  └──────────────────────────────────────────────────────────┘   │
│  ┌──────────────────────────────────────────────────────────┐   │
│  │                      Grafana                              │   │
│  │              (Visualization & Alerting)                   │   │
│  └──────────────────────────────────────────────────────────┘   │
│  ┌──────────────────────────────────────────────────────────┐   │
│  │                   ClickHouse                              │   │
│  │           (Query Analytics storage)                       │   │
│  └──────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────────┘
                              ▲
                              │ Metrics (push)
                              │
        ┌─────────────────────┼─────────────────────┐
        │                     │                     │
   ┌────┴────┐           ┌────┴────┐           ┌────┴────┐
   │  PMM    │           │  PMM    │           │  PMM    │
   │ Client  │           │ Client  │           │ Client  │
   │  (pg1)  │           │(haproxy)│           │ (etcd)  │
   └─────────┘           └─────────┘           └─────────┘
```

### How It Works

#### PMM Server

PMM Server runs as a Docker container and includes:

- **VictoriaMetrics**: High-performance time-series database (Prometheus-compatible)
- **Grafana**: Visualization platform with pre-built dashboards
- **ClickHouse**: Columnar database for Query Analytics
- **PMM Management API**: REST API for configuration

Key characteristics:
- Single container deployment
- Persistent storage via Docker volume
- HTTPS on port 443
- Resource requirements: 2+ CPU cores, 4+ GB RAM, 100+ GB disk

#### PMM Client

PMM Client is installed on each monitored node and includes:

- **pmm-agent**: Orchestrates all local exporters
- **node_exporter**: Linux system metrics
- **postgres_exporter**: PostgreSQL-specific metrics
- **vmagent**: Pushes metrics to PMM Server

The client uses a "push" model - agents actively send metrics to the server.

#### Metrics Collection

```
PostgreSQL Node
┌─────────────────────────────────────────────────────────────┐
│  ┌───────────────────────────────────────────────────────┐  │
│  │                    pmm-agent                          │  │
│  │                  (orchestrator)                       │  │
│  └───────────────────────────────────────────────────────┘  │
│       │                  │                  │               │
│       ▼                  ▼                  ▼               │
│  ┌─────────┐       ┌──────────┐      ┌──────────────┐       │
│  │  node   │       │ postgres │      │   vmagent    │       │
│  │exporter │       │ exporter │      │  (shipper)   │       │
│  └────┬────┘       └────┬─────┘      └──────┬───────┘       │
│       │                 │                   │               │
│       │                 │                   │               │
└───────┼─────────────────┼───────────────────┼───────────────┘
        │                 │                   │
        └─────────────────┼───────────────────┘
                          │
                          ▼
                    PMM Server
```

### Monitored Services

| Service | Exporter | Metrics |
|---------|----------|---------|
| Linux | node_exporter | CPU, memory, disk, network, load |
| PostgreSQL | postgres_exporter | Connections, transactions, locks, replication, buffers |
| HAProxy | external-exporter | Sessions, backends, health, errors |
| Query Analytics | QAN agent | Slow queries, query plans, statistics |

### Key Dashboards

PMM includes pre-built dashboards:

1. **Node Summary**: CPU, memory, disk I/O, network
2. **PostgreSQL Instance Summary**: Connections, transactions, tuple operations
3. **PostgreSQL Replication**: Lag, slot status, WAL generation
4. **Query Analytics**: Slow queries, execution plans, query fingerprints
5. **HAProxy Instance Summary**: Frontend/backend stats, sessions

### pg_stat_monitor Extension

This setup uses `pg_stat_monitor` instead of `pg_stat_statements`:

| Feature | pg_stat_statements | pg_stat_monitor |
|---------|-------------------|-----------------|
| Query aggregation | Basic | Advanced (histogram buckets) |
| Query plans | No | Yes |
| Client info | No | Yes (application name, client IP) |
| Time distribution | No | Yes (percentiles) |
| Performance | Good | Better memory efficiency |

pg_stat_monitor is included in Percona Distribution for PostgreSQL.

### PMM Configuration

#### Enabling PMM

```yaml
# group_vars/all/main.yml
pmm_enabled: true
pmm_postgres_extension: "pg_stat_monitor"  # or pg_stat_statements
haproxy_prometheus_enabled: true           # Auto-enabled with pmm_enabled
```

#### PMM Server Settings

```yaml
# group_vars/all/main.yml
pmm_server_docker_image: "percona/pmm-server:3"
pmm_server_https_port: 443
pmm_server_http_port: 80
pmm_server_memory_limit: "4g"
```

### Essential Commands

```bash
# Check PMM client status
pmm-admin status

# List monitored services
pmm-admin list

# Check agent configuration
pmm-admin config

# Add PostgreSQL manually
pmm-admin add postgresql \
  --username=pmm \
  --password=<password> \
  --host=localhost \
  --port=5432 \
  --query-source=pg_stat_monitor

# Add HAProxy manually
pmm-admin add haproxy \
  --listen-port=8404 \
  my-haproxy

# Remove a service
pmm-admin remove postgresql pg1-postgresql

# Check PMM server health (from server)
docker exec pmm-server pmm-admin status
```

### Accessing PMM

1. **Web Interface**: `https://<monitoring-server>:443`
2. **Default credentials**: `admin` / `admin` (change on first login)
3. **API**: `https://<monitoring-server>:443/v1/`

### Alerting

PMM supports alerting through Grafana:

1. Navigate to Alerting → Alert Rules
2. Create rules based on metrics:
   - Replication lag > 1 minute
   - Connection count > 80% of max_connections
   - Disk usage > 80%
   - Query latency > threshold
3. Configure notification channels (email, Slack, PagerDuty)

### Resource Requirements

| Component | CPU | Memory | Disk |
|-----------|-----|--------|------|
| PMM Server | 2+ cores | 4+ GB | 100+ GB (SSD recommended) |
| PMM Client | Minimal | ~50 MB | ~100 MB |

Disk usage grows with:
- Number of monitored services
- Metrics retention period (default 30 days)
- Query Analytics data volume

### Troubleshooting PMM

```bash
# Check PMM agent logs
journalctl -u pmm-agent -f

# Check PMM server container
docker logs pmm-server --tail 100

# Verify server connectivity
curl -sk https://<pmm-server>:443/v1/readyz

# Test authentication
curl -sk -u admin:password https://<pmm-server>:443/v1/server/settings

# Re-register client (force)
pmm-admin config \
  --server-url=https://admin:password@<pmm-server>:443 \
  --server-insecure-tls \
  --force

# Check exported metrics
curl -s http://localhost:42001/metrics | head -50
```

---

## How Components Work Together

### Normal Operation

```
Application
    │
    │ postgresql://app:pass@VIP:5432/mydb
    ▼
┌─────────────────┐
│   Keepalived    │──── Virtual IP ────┐
│   (MASTER)      │                    │
└─────────────────┘                    │
         │                             │
         ▼                             │
┌─────────────────┐                    │
│    HAProxy      │ ◄──────────────────┘
│  (Active)       │
└────────┬────────┘
         │
         │ Health checks every 3s
         │ GET /primary → pg1 returns 200
         │
         ▼
┌─────────────────┐
│   PostgreSQL    │
│   (Primary)     │──────────────┐
│   pg1           │              │
└────────┬────────┘              │
         │                       │
         │ Streaming             │ Leader key
         │ Replication           │ renewal
         │                       │
    ┌────┴────┐                  │
    │         │                  ▼
┌───┴───┐ ┌───┴───┐     ┌──────────────┐
│pg2    │ │pg3    │     │    etcd      │
│Replica│ │Replica│     │  (Consensus) │
└───────┘ └───────┘     └──────────────┘
```

### Failover Sequence

When pg1 (primary) fails:

```
T+0s:   pg1 stops responding
        HAProxy health check fails (GET /primary → timeout)

T+3s:   HAProxy marks pg1 as DOWN
        (after 3 failed checks)

T+10s:  pg1 fails to renew leader key in etcd

T+30s:  Leader key TTL expires
        Patroni on pg2 and pg3 see no leader

T+31s:  pg2 and pg3 check eligibility
        - Replication lag OK?
        - Not excluded from promotion?

T+32s:  pg2 acquires leader key (wins race)
        pg2 promotes PostgreSQL to primary

T+33s:  pg3 reconfigures to follow pg2

T+34s:  HAProxy detects pg2 as primary
        (GET /primary → pg2 returns 200)

T+35s:  Connections resume via HAProxy → pg2

Total failover time: ~35 seconds
```

---

## Failure Scenarios

### Scenario 1: Primary PostgreSQL Fails

**What happens:**
1. Patroni on primary loses its leader key in etcd
2. A replica is promoted to primary
3. HAProxy routes new connections to new primary
4. Applications may see brief connection errors

**Application impact:**
- In-flight transactions are lost
- ~30 second interruption
- New connections routed to new primary

**Recovery:**
- Old primary rejoins as replica (if recoverable)
- Or reinitialize: `patronictl reinit postgres_ha_cluster pg1`

### Scenario 2: HAProxy Node Fails

**What happens:**
1. Keepalived detects HAProxy is down
2. VIP moves to backup HAProxy node
3. TCP connections reset, applications reconnect

**Application impact:**
- Active connections dropped
- ~3 second interruption
- New connections work immediately

### Scenario 3: etcd Node Fails

**What happens (1 of 3 nodes):**
- Remaining 2 nodes maintain quorum
- No impact on database operations
- Leader election still possible

**What happens (2 of 3 nodes):**
- Quorum lost
- Patroni enters read-only mode
- No automatic failover possible
- Database continues operating

**Recovery:**
- Restore etcd nodes
- Cluster returns to normal automatically

### Scenario 4: Network Partition

**Scenario**: pg1 can reach etcd, but pg2/pg3 cannot

**What happens:**
- pg1 remains primary (can reach etcd)
- pg2/pg3 demote to replica (cannot renew keys)
- No split-brain (etcd ensures single leader)

**Application impact:**
- Clients that can reach pg1 continue working
- Clients on isolated network segment cannot connect

### Scenario 5: Complete Cluster Failure

**Recovery procedure:**

1. Restore etcd first:
   ```bash
   systemctl start etcd  # On all etcd nodes
   etcdctl endpoint health --cluster
   ```

2. Find node with most recent data:
   ```bash
   # On each PostgreSQL node
   pg_controldata /var/lib/postgresql/18/main | grep "Latest checkpoint"
   ```

3. Start Patroni on most recent node first:
   ```bash
   systemctl start patroni  # On most recent node
   ```

4. Reinitialize other nodes:
   ```bash
   patronictl reinit postgres_ha_cluster pg2
   patronictl reinit postgres_ha_cluster pg3
   ```

5. Restore HAProxy/Keepalived:
   ```bash
   systemctl start haproxy keepalived
   ```

---

## Additional Resources

- [PostgreSQL Documentation](https://www.postgresql.org/docs/)
- [Patroni Documentation](https://patroni.readthedocs.io/)
- [etcd Documentation](https://etcd.io/docs/)
- [HAProxy Documentation](https://www.haproxy.org/#docs)
- [PgBouncer Documentation](https://www.pgbouncer.org/)
- [pgBackRest Documentation](https://pgbackrest.org/)
- [PMM Documentation](https://docs.percona.com/percona-monitoring-and-management/)
- [pg_stat_monitor Documentation](https://docs.percona.com/pg-stat-monitor/)
- [Percona PostgreSQL Documentation](https://docs.percona.com/postgresql/)
