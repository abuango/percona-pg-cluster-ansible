# Percona PostgreSQL 18 High Availability Cluster

Ansible automation for deploying a highly available PostgreSQL cluster using Percona Distribution for PostgreSQL 18 with Patroni, etcd, HAProxy, Keepalived, PgBouncer, pgBackRest, and PMM (Percona Monitoring and Management).

---

## Disclaimer

> **EXPERIMENTAL SOFTWARE - USE WITH CARE**
>
> This project is provided as-is for educational and development purposes. While it implements production-grade patterns and best practices, it should be thoroughly tested in a non-production environment before any production use.
>
> **Before using in production:**
> - Test thoroughly in a staging environment that mirrors production
> - Perform disaster recovery drills (failover, restore from backup)
> - Review all security configurations for your specific requirements
> - Validate network security rules and firewall configurations
> - Test backup and restore procedures end-to-end
> - Review and adjust resource limits for your workload
>
> The authors are not responsible for any data loss, downtime, or other issues that may arise from using this software. Always maintain proper backups and have a tested disaster recovery plan.

---

## Table of Contents

- [Overview](#overview)
- [Architecture](#architecture)
- [Technology Primers](#technology-primers)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Configuration](#configuration)
- [Operations](#operations)
- [User Management](#user-management)
- [Backup and Recovery](#backup-and-recovery)
- [Monitoring](#monitoring)
- [Security](#security)
- [Troubleshooting](#troubleshooting)
- [Additional Documentation](#additional-documentation)

---

## Overview

This project provides a complete, automated deployment of a PostgreSQL High Availability cluster suitable for production workloads. It handles the complexity of setting up and configuring multiple interconnected components to provide:

- **Automatic Failover**: If the primary database fails, a replica is automatically promoted (typically <30 seconds)
- **Zero Data Loss Option**: Synchronous replication ensures no committed transactions are lost
- **Connection Transparency**: Applications connect to a single endpoint; routing happens automatically
- **Horizontal Read Scaling**: Read queries can be distributed across replicas
- **Continuous Backup**: Point-in-time recovery with local and cloud storage options
- **Connection Pooling**: Efficiently handle thousands of application connections

### Key Features

| Feature | Description |
|---------|-------------|
| **Drop-in Replacement** | Uses standard PostgreSQL port 5432 - no application changes needed |
| **Automatic Failover** | Patroni handles leader election with <30 second failover time |
| **TLS Security** | etcd and Patroni REST API secured with auto-generated certificates |
| **Dedicated etcd Cluster** | Separate consensus cluster prevents correlated failures |
| **Connection Pooling** | Optional PgBouncer provides 10x+ connection efficiency |
| **Multi-cloud Backup** | Local + S3/GCS/Azure backup repositories via pgBackRest |
| **Comprehensive Monitoring** | Optional PMM for metrics, query analytics, and alerting |
| **User Management** | Playbooks for creating users, databases, and managing privileges |
| **Resource Limits** | Systemd limits prevent runaway processes from affecting the system |

---

## Architecture

```
                        ┌─────────────────────┐
                        │   Virtual IP / LB   │
                        │   (Port 5432 R/W)   │
                        │   (Port 5433 R/O)   │
                        └──────────┬──────────┘
                                   │
              ┌────────────────────┼────────────────────┐
              │                    │                    │
         ┌────┴────┐          ┌────┴────┐          ┌────┴────┐
         │HAProxy1 │          │HAProxy2 │          │   ...   │
         │Keepalived│         │Keepalived│         │         │
         └────┬────┘          └────┬────┘          └────┬────┘
              │                    │                    │
              └────────────────────┼────────────────────┘
                                   │
              ┌────────────────────┼────────────────────┐
              │                    │                    │
         ┌────┴────┐          ┌────┴────┐          ┌────┴────┐
         │   pg1   │          │   pg2   │          │   pg3   │
         │PostgreSQL│         │PostgreSQL│         │PostgreSQL│
         │ Patroni │          │ Patroni │          │ Patroni │
         │PgBouncer│          │PgBouncer│          │PgBouncer│
         └────┬────┘          └────┬────┘          └────┬────┘
              │                    │                    │
              └────────────────────┼────────────────────┘
                                   │
         ┌─────────────────────────┼─────────────────────────┐
         │                         │                         │
    ┌────┴────┐               ┌────┴────┐               ┌────┴────┐
    │  etcd1  │               │  etcd2  │               │  etcd3  │
    │  (TLS)  │               │  (TLS)  │               │  (TLS)  │
    └─────────┘               └─────────┘               └─────────┘
                                   │
                        ┌──────────┴──────────┐
                        │   Backup Server     │
                        │    pgBackRest       │
                        │   (SSH Protocol)    │
                        └─────────────────────┘
```

### Data Flow

1. **Application Connection**: Apps connect to the Virtual IP (or external load balancer) on port 5432 for read-write or 5433 for read-only
2. **Load Balancing**: HAProxy routes connections based on Patroni health checks - only the current primary accepts writes
3. **PostgreSQL Processing**: Patroni manages PostgreSQL, handling replication and automatic failover
4. **Consensus**: etcd stores cluster state and coordinates leader election
5. **Backup**: pgBackRest continuously archives WAL and performs scheduled backups

---

## Technology Primers

New to these technologies? Here's what each component does and why it's needed.

### PostgreSQL

**What it is**: PostgreSQL is a powerful, open-source object-relational database system with over 35 years of active development.

**Why we use it**: PostgreSQL offers enterprise-class features including ACID compliance, MVCC, point-in-time recovery, tablespaces, asynchronous replication, nested transactions, and sophisticated query optimization.

**In this setup**: We use Percona Distribution for PostgreSQL, which adds performance and operational enhancements while maintaining 100% compatibility with upstream PostgreSQL.

**Key concepts**:
- **Primary/Replica**: One server accepts writes (primary), others receive replicated data (replicas)
- **WAL (Write-Ahead Log)**: Transaction log used for replication and recovery
- **Streaming Replication**: Real-time replication from primary to replicas

### Patroni

**What it is**: Patroni is a cluster manager for PostgreSQL that handles automatic failover and maintains high availability.

**Why we need it**: PostgreSQL alone doesn't know how to automatically fail over. If the primary dies, someone (or something) needs to promote a replica. Patroni automates this.

**How it works**:
1. Patroni runs alongside PostgreSQL on each node
2. All Patroni instances communicate via etcd to agree on who is the leader
3. Patroni exposes a REST API that reports each node's role (primary/replica)
4. If the primary fails, Patroni automatically promotes the most up-to-date replica
5. Other replicas automatically reconfigure to follow the new primary

**Key concepts**:
- **Leader Election**: Patroni uses etcd's distributed consensus to elect a leader
- **Fencing**: Ensures the old primary stops accepting writes before promoting a new one
- **REST API**: HTTP endpoints (`/primary`, `/replica`) used by HAProxy for routing

### etcd

**What it is**: etcd is a distributed, reliable key-value store used for shared configuration and service discovery.

**Why we need it**: Patroni needs a "source of truth" that all nodes agree on. etcd provides distributed consensus - even if some nodes fail, the cluster agrees on the current state.

**Why dedicated nodes**: We run etcd on separate servers because:
- etcd is sensitive to disk latency; PostgreSQL's heavy I/O could affect it
- etcd failures shouldn't correlate with PostgreSQL failures
- Allows independent scaling and maintenance

**Key concepts**:
- **Quorum**: Majority of nodes (2/3, 3/5) must agree for changes
- **Raft Consensus**: Algorithm ensuring all nodes see the same data
- **Leader**: One etcd node handles all writes, others replicate

**Sizing**:
- 3 nodes: Tolerates 1 failure (minimum for HA)
- 5 nodes: Tolerates 2 failures (recommended for production)
- Always use odd numbers to avoid split-brain scenarios

### HAProxy

**What it is**: HAProxy is a high-performance TCP/HTTP load balancer and proxy server.

**Why we need it**: Applications need a single endpoint to connect to. HAProxy:
- Routes read-write traffic to the primary (port 5432)
- Load-balances read-only traffic across replicas (port 5433)
- Performs health checks to detect primary/replica status

**How it works with Patroni**:
1. HAProxy checks Patroni's REST API (`/primary`, `/replica`) on each PostgreSQL node
2. Nodes returning HTTP 200 for `/primary` receive read-write traffic
3. Nodes returning HTTP 200 for `/replica` receive read-only traffic
4. If a node fails health checks, HAProxy stops sending traffic to it

**Key concepts**:
- **Backend**: Pool of servers that receive traffic
- **Health Check**: Periodic tests to verify servers are working
- **Stats Page**: Web interface showing backend health (port 7000)

### Keepalived

**What it is**: Keepalived provides high availability for Linux systems through VRRP (Virtual Router Redundancy Protocol).

**Why we need it**: If we have two HAProxy servers, applications need one IP to connect to. Keepalived:
- Manages a floating Virtual IP (VIP) between HAProxy servers
- If the active HAProxy fails, the VIP moves to the backup within seconds

**How it works**:
1. HAProxy servers run Keepalived with VRRP
2. One server is MASTER (holds the VIP), others are BACKUP
3. MASTER sends heartbeats; if heartbeats stop, BACKUP takes over
4. Applications always connect to the VIP, unaware of which HAProxy is active

**Alternative**: In cloud environments (AWS, GCP, Azure), use the cloud provider's load balancer instead.

### PgBouncer

**What it is**: PgBouncer is a lightweight connection pooler for PostgreSQL.

**Why we need it**: PostgreSQL creates a new process for each connection (~10MB RAM). With thousands of application connections, this becomes unsustainable. PgBouncer:
- Maintains a small pool of actual database connections
- Multiplexes many client connections over fewer database connections
- Dramatically reduces memory usage and connection overhead

**Pool modes**:
- **Session**: Connection assigned for entire client session (safest, least efficient)
- **Transaction**: Connection assigned per transaction (balanced, most common)
- **Statement**: Connection returned after each statement (most efficient, limited use cases)

**Key concepts**:
- **Client Connection**: Connection from application to PgBouncer
- **Server Connection**: Connection from PgBouncer to PostgreSQL
- **Pool Size**: Number of server connections maintained

### pgBackRest

**What it is**: pgBackRest is a reliable, feature-rich backup and restore solution for PostgreSQL.

**Why we need it**: Replication is not backup. If someone accidentally deletes data, that deletion replicates everywhere. pgBackRest provides:
- Full, differential, and incremental backups
- Point-in-time recovery (restore to any moment)
- Parallel backup and restore for performance
- Backup verification and integrity checking
- Cloud storage support (S3, GCS, Azure)

**How it works**:
1. WAL (transaction logs) continuously archived to backup server
2. Scheduled backups capture database state
3. To restore: replay WAL from a backup to any point in time

**Backup types**:
- **Full**: Complete copy of database
- **Differential**: Changes since last full backup
- **Incremental**: Changes since any prior backup

**In this setup**: We use SSH protocol for communication between PostgreSQL nodes and the backup server (simpler than TLS mode).

### PMM (Percona Monitoring and Management)

**What it is**: PMM is an open-source database monitoring platform that provides real-time metrics, query analytics, and alerting for PostgreSQL, MySQL, and MongoDB.

**Why we need it**: Without monitoring, you're flying blind. PMM provides:
- Real-time dashboards for system and database metrics
- Query Analytics (QAN) to identify slow queries
- Alerting for proactive problem detection
- Historical data for capacity planning

**How it works**:
1. PMM Server runs as a Docker container on a dedicated monitoring node
2. PMM Clients are installed on each monitored node
3. Clients push metrics to the server using VictoriaMetrics
4. Grafana provides visualization and alerting

**Key features**:
- **Query Analytics**: See slow queries, execution plans, and query statistics
- **Pre-built Dashboards**: PostgreSQL replication, connections, buffer cache
- **Alerting**: Configure alerts via email, Slack, PagerDuty

**In this setup**: PMM is optional. Enable it by setting `pmm_enabled: true` and adding a monitoring server to your inventory.

---

## Prerequisites

### Server Requirements

**Minimum for High Availability (9-10 servers)**:

| Role | Count | Minimum Specs | Purpose |
|------|-------|---------------|---------|
| etcd | 3 | 2 CPU, 4GB RAM, 20GB SSD | Consensus cluster |
| PostgreSQL | 3 | 4 CPU, 8GB RAM, 100GB SSD | Database cluster |
| HAProxy | 2 | 2 CPU, 2GB RAM, 20GB SSD | Load balancing |
| Backup | 1 | 2 CPU, 4GB RAM, 500GB+ HDD | Backup storage |
| Monitoring | 1 (optional) | 2 CPU, 4GB RAM, 100GB SSD | PMM Server |

**See [Reference Setups](docs/REFERENCE_SETUPS.md) for detailed sizing by workload.**

### Software Requirements

- **Control Node**: Ansible 2.9+, Python 3.x
- **Target Nodes**: Ubuntu 22.04/24.04 or RHEL/Rocky 8/9
- SSH access with sudo privileges to all nodes
- Network connectivity between all nodes

### Network Requirements

- All nodes must resolve each other's hostnames
- Required ports open between nodes (see [Security](#firewall-rules))
- Either a VIP available for Keepalived OR an external load balancer

---

## Quick Start

> **New to this project?** See the comprehensive [Getting Started Guide](docs/GETTING_STARTED.md) for detailed step-by-step instructions.

### 1. Clone and Install Dependencies

```bash
git clone https://github.com/abuango/percona-pg-cluster-ansible.git
cd percona-pg-cluster-ansible

# Install Ansible collections
ansible-galaxy collection install -r requirements.yml
```

### 2. Configure Inventory

Edit `local/inventory.yml` (or `inventory/hosts.yml`) with your server IPs:

```yaml
all:
  children:
    etcd_cluster:
      hosts:
        etcd1:
          ansible_host: 203.0.113.10   # Public IP (SSH access)
          private_ip: 10.0.1.10        # Private IP (cluster communication)
          etcd_name: etcd1
        etcd2:
          ansible_host: 203.0.113.11
          private_ip: 10.0.1.11
          etcd_name: etcd2
        etcd3:
          ansible_host: 203.0.113.12
          private_ip: 10.0.1.12
          etcd_name: etcd3

    postgres_cluster:
      hosts:
        pg1:
          ansible_host: 203.0.113.20
          private_ip: 10.0.1.20
          patroni_name: pg1
        pg2:
          ansible_host: 203.0.113.21
          private_ip: 10.0.1.21
          patroni_name: pg2
        pg3:
          ansible_host: 203.0.113.22
          private_ip: 10.0.1.22
          patroni_name: pg3

    haproxy_nodes:
      hosts:
        haproxy1:
          ansible_host: 203.0.113.30
          private_ip: 10.0.1.30
          keepalived_priority: 110
          keepalived_state: MASTER
        haproxy2:
          ansible_host: 203.0.113.31
          private_ip: 10.0.1.31
          keepalived_priority: 105
          keepalived_state: BACKUP

    backup_servers:
      hosts:
        backup1:
          ansible_host: 203.0.113.40
          private_ip: 10.0.1.40

    # Optional: PMM monitoring server
    monitoring_servers:
      hosts:
        monitoring1:
          ansible_host: 203.0.113.50
          private_ip: 10.0.1.50

  vars:
    ansible_user: root
    ansible_python_interpreter: /usr/bin/python3
```

### 3. Configure Credentials

```bash
# Copy the example file
cp .env.example .env

# Edit with secure passwords
vim .env

# Load the environment
set -a; source .env; set +a

# Validate
./scripts/validate-env.sh
```

**Required environment variables:**

| Variable | Description |
|----------|-------------|
| `PG_SUPERUSER_PASSWORD` | PostgreSQL superuser (postgres) password |
| `PG_REPLICATION_PASSWORD` | Replication user password |
| `PATRONI_API_PASSWORD` | Patroni REST API password |
| `HAPROXY_STATS_PASSWORD` | HAProxy stats page password |
| `KEEPALIVED_AUTH_PASS` | VRRP authentication (max 8 chars) |
| `ETCD_ROOT_PASSWORD` | etcd root user password |

### 4. Configure Network Settings

Edit `group_vars/all/main.yml`:

```yaml
# For Keepalived VIP
use_keepalived: true
virtual_ip: "10.0.0.100"
virtual_ip_interface: eth0

# OR for external load balancer
use_keepalived: false
external_lb_address: "postgres-lb.example.com"

# Restrict database access (IMPORTANT!)
app_subnets:
  - "10.0.0.0/8"
  - "192.168.0.0/16"
```

### 5. Deploy

```bash
# Full deployment
ansible-playbook -i inventory/hosts.yml playbooks/site.yml

# Or deploy in stages:
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags etcd
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags patroni
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags haproxy
ansible-playbook -i inventory/hosts.yml playbooks/deploy-backup.yml
```

### 6. Verify and Connect

```bash
# Check cluster status
ansible -i inventory/hosts.yml pg1 -m shell -a 'patronictl -c /etc/patroni/patroni.yml list'

# Connect to primary (read-write)
psql -h 10.0.0.100 -p 5432 -U postgres

# Connect to replicas (read-only, load balanced)
psql -h 10.0.0.100 -p 5433 -U postgres
```

---

## Configuration

### Directory Structure

```
pg-cluster/
├── ansible.cfg               # Ansible configuration
├── requirements.yml          # Ansible Galaxy dependencies
├── inventory/
│   └── hosts.yml            # Server inventory template
├── local/                    # Local overrides (git-ignored)
│   ├── inventory.yml        # Your actual inventory
│   ├── vars.yml             # Your variable overrides
│   └── .env                 # Your credentials
├── group_vars/
│   ├── all/
│   │   ├── main.yml         # Global configuration
│   │   └── credentials.yml  # Credential mappings (env vars)
│   └── postgres_cluster.yml # PostgreSQL-specific settings
├── vars/
│   └── users.yml.example    # Example user management config
├── roles/
│   ├── common/              # Base setup, repos, /etc/hosts
│   ├── etcd/                # etcd cluster with TLS
│   ├── patroni/             # Patroni/PostgreSQL with TLS
│   ├── pgbouncer/           # Connection pooling
│   ├── pgbackrest/          # Backup (SSH protocol)
│   ├── haproxy/             # Load balancer
│   ├── keepalived/          # VIP failover
│   └── postgres_users/      # User/database management
├── playbooks/
│   ├── site.yml             # Full deployment
│   ├── deploy-postgres.yml  # PostgreSQL only
│   ├── deploy-haproxy.yml   # HAProxy only
│   ├── deploy-backup.yml    # Backup infrastructure
│   ├── backup.yml           # Run backup
│   ├── verify-backup.yml    # Verify backups
│   ├── switchover.yml       # Planned failover
│   ├── cluster-status.yml   # Health check
│   ├── manage-users.yml     # User management
│   ├── create-user.yml      # Quick user creation
│   └── delete-user.yml      # User deletion
└── docs/
    ├── GETTING_STARTED.md   # Step-by-step guide
    ├── TECHNOLOGY_PRIMER.md # Deep dive into components
    ├── SECRETS_MANAGEMENT.md
    ├── REFERENCE_SETUPS.md
    └── TROUBLESHOOTING.md
```

### Local Customizations

For deployment-specific configurations that should never be committed to git, use the `local/` directory:

```bash
# Set up local customizations
cp local/inventory.yml.example local/inventory.yml
cp local/vars.yml.example local/vars.yml
cp .env.example local/.env

# Edit with your actual values
vim local/inventory.yml   # Your server IPs
vim local/vars.yml        # Your configuration overrides
vim local/.env            # Your credentials
```

Then deploy using local files:

```bash
# Load credentials
set -a; source local/.env; set +a

# Deploy using local inventory and variables
ansible-playbook -i local/inventory.yml playbooks/site.yml -e @local/vars.yml
```

All files in `local/` (except examples) are git-ignored, so your customizations stay private.

### Connection Reference

| Purpose | Port | Description |
|---------|------|-------------|
| Primary (R/W) | 5432 | Standard PostgreSQL port, writes go here |
| Replicas (R/O) | 5433 | Load balanced across all replicas |
| PgBouncer | 6432 | Connection pooled access |
| HAProxy Stats | 7000 | Web dashboard (`http://<ip>:7000`) |
| Health Check | 8080 | For external LB health checks |
| Patroni API | 8008 | Internal cluster communication |
| etcd Client | 2379 | Internal cluster communication |
| etcd Peer | 2380 | etcd cluster communication |

---

## Operations

### Check Cluster Status

```bash
# Via Ansible
ansible-playbook -i inventory/hosts.yml playbooks/cluster-status.yml

# Or directly on any PostgreSQL node
patronictl -c /etc/patroni/patroni.yml list
```

Example output:
```
+ Cluster: postgres_ha_cluster --------+----+-----------+
| Member | Host     | Role    | State   | TL | Lag in MB |
+--------+----------+---------+---------+----+-----------+
| pg1    | 10.0.2.1 | Leader  | running |  3 |           |
| pg2    | 10.0.2.2 | Replica | running |  3 |         0 |
| pg3    | 10.0.2.3 | Replica | running |  3 |         0 |
+--------+----------+---------+---------+----+-----------+
```

### Planned Switchover

Move the primary role to a specific node (zero downtime):

```bash
ansible-playbook -i inventory/hosts.yml playbooks/switchover.yml -e target_node=pg2
```

### Restart a Node

```bash
# Restart Patroni (will restart PostgreSQL)
ansible -i inventory/hosts.yml pg1 -m systemd -a "name=patroni state=restarted"
```

### Reinitialize a Replica

If a replica falls too far behind or has corrupted data:

```bash
# On the affected node
ansible -i inventory/hosts.yml pg2 -m shell -a 'systemctl stop patroni && rm -rf /var/lib/postgresql/18/main/* && systemctl start patroni'
```

---

## User Management

### Quick User Creation

Create a user with a database in one command:

```bash
ansible-playbook -i inventory/hosts.yml playbooks/create-user.yml \
  -e "username=myapp" \
  -e "password=secretpass123" \
  -e "database=myapp_db"
```

### Delete a User

```bash
ansible-playbook -i inventory/hosts.yml playbooks/delete-user.yml \
  -e "username=myapp" \
  -e "database=myapp_db"
```

### Complex User Setup

For multiple users with specific privileges, use a vars file:

```bash
# Copy and edit the example
cp vars/users.yml.example vars/users.yml
vim vars/users.yml

# Apply
ansible-playbook -i inventory/hosts.yml playbooks/manage-users.yml -e @vars/users.yml
```

Example `vars/users.yml`:

```yaml
pg_databases:
  - name: app_production
    owner: app_user

pg_users:
  - name: app_user
    password: "{{ lookup('env', 'APP_USER_PASSWORD') }}"
  - name: readonly_user
    password: "{{ lookup('env', 'READONLY_PASSWORD') }}"

pg_privileges:
  - user: app_user
    database: app_production
    type: table
    schema: public
    tables: ALL_IN_SCHEMA
    privs: SELECT,INSERT,UPDATE,DELETE

  - user: readonly_user
    database: app_production
    type: table
    schema: public
    tables: ALL_IN_SCHEMA
    privs: SELECT
```

---

## Backup and Recovery

### Backup Status

```bash
ansible -i inventory/hosts.yml backup1 -m shell -a \
  'sudo -u postgres pgbackrest --stanza=postgres_ha_cluster info'
```

### Run Backup

```bash
# Incremental (default)
ansible-playbook -i inventory/hosts.yml playbooks/backup.yml

# Full backup
ansible-playbook -i inventory/hosts.yml playbooks/backup.yml -e backup_type=full
```

### Verify Backup

```bash
ansible-playbook -i inventory/hosts.yml playbooks/verify-backup.yml
```

### Point-in-Time Recovery

To restore to a specific point in time (run on backup server):

```bash
# Stop Patroni on all nodes first!
# Then on the target node:
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --target="2024-01-15 14:30:00" \
  --target-action=promote \
  restore
```

---

## Monitoring

PMM (Percona Monitoring and Management) provides comprehensive monitoring for your PostgreSQL cluster including real-time metrics, query analytics, and alerting.

### Enable Monitoring

1. **Add monitoring server to inventory** (`local/inventory.yml`):

```yaml
    monitoring_servers:
      hosts:
        monitoring1:
          ansible_host: 203.0.113.50   # Public IP (SSH access)
          private_ip: 10.0.1.50        # Private IP (cluster communication)
```

2. **Enable PMM** in `group_vars/all/main.yml` or `local/vars.yml`:

```yaml
pmm_enabled: true
```

3. **Set PMM credentials** in `local/.env`:

```bash
PMM_ADMIN_PASSWORD='your-secure-password'
PMM_POSTGRES_PASSWORD='your-pg-monitoring-password'
```

4. **Deploy monitoring**:

```bash
ansible-playbook -i local/inventory.yml playbooks/deploy-monitoring.yml
```

### Access PMM

- **Web Interface**: `https://<monitoring-server>:443`
- **Username**: `admin`
- **Password**: Set in `PMM_ADMIN_PASSWORD` (default: `admin`, change on first login)

### What's Monitored

| Node Type | Metrics |
|-----------|---------|
| PostgreSQL | Connections, transactions, replication lag, locks, buffer cache, query analytics |
| HAProxy | Sessions, backend health, connection errors |
| All nodes | CPU, memory, disk I/O, network |

### Useful Commands

```bash
# Check PMM client status on any node
pmm-admin status

# List monitored services
pmm-admin list

# Check PMM server logs
docker logs pmm-server --tail 100
```

See [Technology Primer](docs/TECHNOLOGY_PRIMER.md#pmm-percona-monitoring-and-management) for detailed PMM documentation.

---

## Security

### TLS Certificates

All inter-component communication uses auto-generated TLS certificates:

| Component | Location | Validity |
|-----------|----------|----------|
| etcd | `/etc/etcd/ssl/` | 1 year |
| Patroni | `/etc/patroni/ssl/` | 1 year |
| CA Certificates | Various | 10 years |

To renew certificates:

```bash
# Remove old certs and redeploy
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags etcd
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags patroni
```

### Firewall Rules

| Port | Protocol | Source | Purpose |
|------|----------|--------|---------|
| 22 | TCP | Admin IPs | SSH |
| 5432 | TCP | App subnets, HAProxy | PostgreSQL primary |
| 5433 | TCP | App subnets, HAProxy | PostgreSQL replicas |
| 6432 | TCP | App subnets | PgBouncer |
| 7000 | TCP | Admin IPs | HAProxy stats |
| 8008 | TCP | Cluster nodes | Patroni API |
| 8080 | TCP | Load balancers | Health check |
| 2379 | TCP | Cluster nodes | etcd client |
| 2380 | TCP | etcd nodes | etcd peer |

### pg_hba.conf

Database access is restricted to configured subnets. Edit `group_vars/all/main.yml`:

```yaml
app_subnets:
  - "10.0.0.0/8"
  - "192.168.1.0/24"
```

---

## Troubleshooting

### Quick Diagnostics

```bash
# Cluster status
patronictl -c /etc/patroni/patroni.yml list

# Check all services
ansible -i inventory/hosts.yml all -m shell -a 'systemctl is-active patroni etcd haproxy pgbackrest 2>/dev/null || true'

# View logs
journalctl -u patroni -f      # Patroni/PostgreSQL
journalctl -u etcd -f         # etcd
journalctl -u haproxy -f      # HAProxy
```

### Common Issues

**No Leader Elected**
```bash
# Check etcd health
source /etc/profile.d/etcdctl.sh
etcdctl endpoint health --cluster
```

**Replica Not Streaming**
```bash
# Check replication lag
patronictl -c /etc/patroni/patroni.yml list

# Reinitialize if needed
systemctl stop patroni
rm -rf /var/lib/postgresql/18/main/*
systemctl start patroni
```

**HAProxy Not Routing**
```bash
# Check backend status
curl -s http://localhost:7000/stats | grep -E "postgres|UP|DOWN"

# Test Patroni endpoints
curl -s http://pg1:8008/primary
curl -s http://pg1:8008/replica
```

**Backup Failing**
```bash
# Check pgBackRest
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster check

# Test SSH connectivity (backup server to PostgreSQL)
sudo -u postgres ssh postgres@pg1 hostname
```

See [Troubleshooting Guide](docs/TROUBLESHOOTING.md) for comprehensive diagnostics.

---

## Additional Documentation

| Document | Description |
|----------|-------------|
| [Getting Started](docs/GETTING_STARTED.md) | Step-by-step deployment walkthrough |
| [Technology Primer](docs/TECHNOLOGY_PRIMER.md) | Deep dive into each component |
| [Secrets Management](docs/SECRETS_MANAGEMENT.md) | Credentials, env vars, GitLab CI/CD |
| [Reference Setups](docs/REFERENCE_SETUPS.md) | Hardware recommendations by workload |
| [Troubleshooting](docs/TROUBLESHOOTING.md) | Problem diagnosis and resolution |

---

## Resources

- [Percona PostgreSQL Documentation](https://docs.percona.com/postgresql/)
- [Patroni Documentation](https://patroni.readthedocs.io/)
- [pgBackRest Documentation](https://pgbackrest.org/)
- [etcd Documentation](https://etcd.io/docs/)
- [HAProxy Documentation](https://www.haproxy.org/#docs)
- [PgBouncer Documentation](https://www.pgbouncer.org/)

---

## Contributing

Contributions are welcome! Please:

1. Test changes in a non-production environment
2. Update documentation as needed
3. Follow existing code style and patterns
4. Submit a pull request with a clear description

---

## License

This project is provided under the MIT License. See [LICENSE](LICENSE) for details.

**Remember: This is experimental software. Test thoroughly before any production use.**
