# Project: Percona PostgreSQL 18 High Availability Cluster

## Overview

Production-grade Ansible automation for deploying a highly available PostgreSQL cluster using Percona Distribution for PostgreSQL 18 with Patroni, etcd, HAProxy, keepalived, PgBouncer, pgBackRest, and PMM (Percona Monitoring and Management).

**Status**: Experimental - test thoroughly before production use.

## Architecture

```
                    ┌─────────────────────┐
                    │   Virtual IP / LB   │
                    │   (Port 5432 R/W)   │
                    │   (Port 5433 R/O)   │
                    └──────────┬──────────┘
                               │
              ┌────────────────┼────────────────┐
              │                │                │
         ┌────┴────┐      ┌────┴────┐      ┌────┴────┐
         │HAProxy1 │      │HAProxy2 │      │   ...   │
         │keepalived│     │keepalived│     │         │
         └────┬────┘      └────┬────┘      └────┬────┘
              │                │                │
              └────────────────┼────────────────┘
                               │
              ┌────────────────┼────────────────┐
              │                │                │
         ┌────┴────┐      ┌────┴────┐      ┌────┴────┐
         │   pg1   │      │   pg2   │      │   pg3   │
         │PostgreSQL│     │PostgreSQL│     │PostgreSQL│
         │ Patroni │      │ Patroni │      │ Patroni │
         │PgBouncer│      │PgBouncer│      │PgBouncer│
         └────┬────┘      └────┬────┘      └────┬────┘
              │                │                │
              └────────────────┼────────────────┘
                               │
         ┌─────────────────────┼─────────────────────┐
         │                     │                     │
    ┌────┴────┐           ┌────┴────┐           ┌────┴────┐
    │  etcd1  │           │  etcd2  │           │  etcd3  │
    │  (TLS)  │           │  (TLS)  │           │  (TLS)  │
    └─────────┘           └─────────┘           └─────────┘
                               │
                    ┌──────────┴──────────┐
                    │   Backup Server     │
                    │    pgBackRest       │
                    │   (SSH Protocol)    │
                    └─────────────────────┘
                               │
                    ┌──────────┴──────────┐
                    │   PMM Server        │
                    │   (monitoring1)     │
                    │   Port 443 HTTPS    │
                    └─────────────────────┘
                               │
              PMM Clients on all nodes
```

## Key Design Decisions

1. **Dedicated etcd cluster** - etcd runs on separate nodes from PostgreSQL to prevent correlated failures
2. **TLS everywhere** - etcd peer/client and Patroni REST API use auto-generated certificates
3. **SSH for backup** - pgBackRest uses SSH protocol (simpler than TLS mode) for backup communication
4. **Drop-in replacement** - HAProxy exposes standard PostgreSQL port 5432 for primary, 5433 for replicas
5. **Multi-cloud backup** - pgBackRest supports local + S3/GCS/Azure repositories
6. **Connection pooling** - Optional PgBouncer for high-connection workloads
7. **Restricted access** - pg_hba.conf limited to configured `app_subnets` (not 0.0.0.0/0)
8. **Secrets via environment** - All credentials loaded from env vars, safe for git commits
9. **Comprehensive monitoring** - Optional PMM (Percona Monitoring and Management) for PostgreSQL, HAProxy, and system metrics

## Directory Structure

```
pg-cluster/
├── CLAUDE.md                 # This file (AI assistant context)
├── README.md                 # Main documentation
├── ansible.cfg
├── requirements.yml
├── inventory/
│   ├── hosts.yml             # Server inventory TEMPLATE (use local/ for actual IPs)
│   └── group_vars -> ../group_vars  # Symlink for Ansible variable loading
├── local/                    # Local overrides (git-ignored, for actual deployments)
│   ├── inventory.yml         # Your actual server IPs
│   ├── vars.yml              # Your variable overrides
│   └── .env                  # Your credentials
├── group_vars/
│   ├── all/
│   │   ├── main.yml          # Global config (TLS, network, backup settings)
│   │   └── credentials.yml   # Maps env vars to Ansible vars (no secrets here!)
│   └── postgres_cluster.yml  # PostgreSQL-specific parameters
├── vars/
│   └── users.yml.example     # Example user management configuration
├── docs/
│   ├── GETTING_STARTED.md    # Step-by-step deployment walkthrough
│   ├── TECHNOLOGY_PRIMER.md  # Deep dive into each component
│   ├── SECRETS_MANAGEMENT.md # Credentials, env vars, GitLab CI setup
│   ├── REFERENCE_SETUPS.md   # Hardware recommendations by workload size
│   └── TROUBLESHOOTING.md    # Comprehensive troubleshooting guide
├── scripts/
│   └── validate-env.sh       # Validates required environment variables
├── roles/
│   ├── common/               # Base setup, repos, /etc/hosts
│   ├── etcd/                 # etcd with TLS (peer + client certs)
│   ├── patroni/              # Patroni/PostgreSQL with TLS
│   ├── pgbouncer/            # Connection pooling
│   ├── pgbackrest/           # Backup with SSH + cloud repos
│   ├── haproxy/              # Load balancer with health checks
│   ├── keepalived/           # VIP failover with backend verification
│   ├── postgres_users/       # PostgreSQL user/database/privilege management
│   ├── pmm_server/           # PMM Server (Docker-based)
│   └── pmm_client/           # PMM Client for all nodes
└── playbooks/
    ├── group_vars -> ../group_vars  # Symlink for Ansible variable loading
    ├── site.yml              # Full deployment
    ├── deploy-postgres.yml   # PostgreSQL only
    ├── deploy-haproxy.yml    # HAProxy only
    ├── deploy-backup.yml     # Backup infra only
    ├── backup.yml            # Run backup
    ├── verify-backup.yml     # Verify backups
    ├── switchover.yml        # Planned failover
    ├── cluster-status.yml    # Health check
    ├── manage-users.yml      # Full user/database/privilege management
    ├── create-user.yml       # Quick single user creation
    ├── delete-user.yml       # User deletion with cleanup
    └── deploy-monitoring.yml # PMM monitoring deployment
```

## Important Files

| File | Purpose |
|------|---------|
| `.env.example` | Template for environment variables (copy to local/.env) |
| `local/inventory.yml` | Your actual server IPs (git-ignored) |
| `local/vars.yml` | Your variable overrides (git-ignored) |
| `local/.env` | Your credentials (git-ignored) |
| `inventory/hosts.yml` | Template inventory with CHANGE_ME placeholders |
| `group_vars/all/credentials.yml` | Maps env vars to Ansible vars |
| `group_vars/all/main.yml` | Central configuration - TLS, subnets, cloud backup |
| `group_vars/postgres_cluster.yml` | PostgreSQL tuning parameters |
| `vars/users.yml.example` | Example user/database/privilege configuration |
| `roles/etcd/tasks/tls.yml` | Auto-generates etcd CA and node certificates |
| `roles/patroni/tasks/tls.yml` | Auto-generates Patroni REST API certificates |
| `roles/patroni/tasks/etcd-client-cert.yml` | Generates client certs for Patroni→etcd |
| `roles/patroni/templates/patroni.yml.j2` | Main Patroni configuration template |
| `roles/pgbackrest/tasks/ssh.yml` | SSH key setup for backup communication |
| `roles/postgres_users/tasks/main.yml` | User/database/privilege management |
| `roles/keepalived/templates/check_haproxy.sh.j2` | Health check that verifies backends are UP |
| `roles/pmm_server/tasks/main.yml` | PMM Server Docker deployment |
| `roles/pmm_client/tasks/main.yml` | PMM Client installation and registration |
| `roles/patroni/tasks/pmm-user.yml` | PMM database user and extension setup |
| `.gitlab-ci.yml` | GitLab CI/CD pipeline for automated deployment |

## Common Tasks

### Setup Local Configuration (Required First!)
```bash
# Set up local directory for your deployment
cp local/inventory.yml.example local/inventory.yml
cp local/vars.yml.example local/vars.yml
cp .env.example local/.env

# Edit with your actual values
vim local/inventory.yml   # Your server IPs
vim local/.env            # Your credentials

# Load credentials
set -a; source local/.env; set +a
./scripts/validate-env.sh
```

### Deploy Full Cluster
```bash
set -a; source local/.env; set +a
ansible-playbook -i local/inventory.yml playbooks/site.yml
```

### Check Cluster Status
```bash
# On any PostgreSQL node:
patronictl -c /etc/patroni/patroni.yml list
```

### Planned Switchover
```bash
ansible-playbook -i local/inventory.yml playbooks/switchover.yml -e target_node=pg2
```

### User Management
```bash
# Quick user with database
ansible-playbook -i local/inventory.yml playbooks/create-user.yml \
  -e "username=myapp" \
  -e "password=secretpass123" \
  -e "database=myapp_db"

# Delete user
ansible-playbook -i local/inventory.yml playbooks/delete-user.yml \
  -e "username=myapp" -e "database=myapp_db"

# Complex setup with vars file
cp vars/users.yml.example vars/users.yml
vim vars/users.yml
ansible-playbook -i local/inventory.yml playbooks/manage-users.yml -e @vars/users.yml
```

### Backup Operations
```bash
# Incremental backup
ansible-playbook -i local/inventory.yml playbooks/backup.yml

# Full backup
ansible-playbook -i local/inventory.yml playbooks/backup.yml -e backup_type=full

# Verify backup
ansible-playbook -i local/inventory.yml playbooks/verify-backup.yml

# Check backup status
ansible -i local/inventory.yml backup_servers -m shell -a 'sudo -u postgres pgbackrest --stanza=postgres_ha_cluster info'
```

### etcd Health
```bash
# On any etcd node:
source /etc/profile.d/etcdctl.sh
etcdctl endpoint health --cluster
etcdctl endpoint status --cluster -w table
```

### PMM Monitoring
```bash
# Deploy PMM (set pmm_enabled: true in local/vars.yml first)
ansible-playbook -i local/inventory.yml playbooks/deploy-monitoring.yml -e @local/vars.yml

# Or deploy with full cluster
ansible-playbook -i local/inventory.yml playbooks/site.yml -e @local/vars.yml

# Check PMM client status on any node
pmm-admin status
pmm-admin list

# Access PMM web interface
# https://<monitoring1-ip>:443
# Username: admin
```

## Configuration Highlights

### Credentials (via environment variables)
Required env vars (see `.env.example`):
- `PG_SUPERUSER_PASSWORD` - PostgreSQL superuser
- `PG_REPLICATION_PASSWORD` - Replication user
- `PATRONI_API_PASSWORD` - Patroni REST API
- `HAPROXY_STATS_PASSWORD` - HAProxy dashboard
- `KEEPALIVED_AUTH_PASS` - VRRP auth (max 8 chars)
- `ETCD_ROOT_PASSWORD` - etcd root user

Optional (for PMM monitoring):
- `PMM_ADMIN_PASSWORD` - PMM web interface admin
- `PMM_POSTGRES_PASSWORD` - PMM PostgreSQL monitoring user

### Security (group_vars/all/main.yml)
- `etcd_tls_enabled: true` - Enables etcd TLS
- `patroni_tls_enabled: true` - Enables Patroni REST API TLS
- `pgbackrest_protocol: ssh` - Uses SSH for backup (simpler than TLS)
- `app_subnets` - List of CIDRs allowed in pg_hba.conf

### Cloud Backup (group_vars/all/main.yml)
```yaml
pgbackrest_cloud_enabled: true
pgbackrest_s3_bucket: "bucket-name"      # For AWS S3
pgbackrest_gcs_bucket: "bucket-name"     # For GCP
pgbackrest_azure_container: "container"  # For Azure
```

### Connection Pooling (group_vars/all/main.yml)
```yaml
pgbouncer_enabled: true
pgbouncer_pool_mode: "transaction"
pgbouncer_max_client_conn: 1000
```

### Synchronous Replication (group_vars/postgres_cluster.yml)
```yaml
patroni_dcs:
  synchronous_mode: true
  synchronous_mode_strict: true
  synchronous_node_count: 1
```

### PMM Monitoring (group_vars/all/main.yml)
```yaml
pmm_enabled: true
pmm_postgres_extension: "pg_stat_monitor"  # or pg_stat_statements
haproxy_prometheus_enabled: true           # Auto-enabled when pmm_enabled is true
```

## Port Reference

| Port | Service | Access |
|------|---------|--------|
| 5432 | PostgreSQL/HAProxy Primary | App servers |
| 5433 | HAProxy Replicas (R/O) | App servers |
| 6432 | PgBouncer | App servers |
| 7000 | HAProxy Stats | Admins |
| 8008 | Patroni REST API | Cluster internal |
| 8080 | HAProxy Health Check | Load balancers |
| 2379 | etcd Client | Cluster internal |
| 2380 | etcd Peer | etcd nodes only |
| 22   | SSH (pgBackRest) | Backup server ↔ PG nodes |
| 443  | PMM Server HTTPS | Admins |
| 80   | PMM Server HTTP | Redirects to HTTPS |
| 8404 | HAProxy Prometheus | PMM Client |
| 42000 | PMM Agent | Local only |

## Minimum Server Requirements

| Setup | PostgreSQL | etcd | HAProxy | Backup | Monitoring | Total |
|-------|------------|------|---------|--------|------------|-------|
| Small Prod | 3 | 3 | 2 | 1 | 1 (optional) | 9-10 |
| Medium Prod | 3 | 3 | 2 | 1 | 1 | 10 |
| Large Prod | 5 | 5 | 3 | 2 | 1 | 16 |

PMM Server requirements: 2+ CPU cores, 4+ GB RAM, 100+ GB disk

See `docs/REFERENCE_SETUPS.md` for detailed hardware specifications.

## Troubleshooting Quick Reference

### No Leader
```bash
# Check etcd health
source /etc/profile.d/etcdctl.sh
etcdctl endpoint health --cluster

# Check Patroni logs
journalctl -u patroni -n 100
```

### Replication Lag / Wrong Timeline
```bash
patronictl -c /etc/patroni/patroni.yml list
psql -c "SELECT * FROM pg_stat_replication;"

# Reinitialize replica on wrong timeline
systemctl stop patroni
rm -rf /var/lib/postgresql/18/main/*
systemctl start patroni
```

### HAProxy Not Routing
```bash
# Check if HAProxy is listening
ss -tlnp | grep -E "5432|5433"

# Check backend status
echo "show stat" | socat stdio /run/haproxy/admin.sock | grep postgres

# Test Patroni endpoints
curl -s http://<pg-node>:8008/primary
curl -s http://<pg-node>:8008/replica
```

### Backup Issues (SSH)
```bash
# Test SSH connectivity
sudo -u postgres ssh postgres@pg1 hostname

# Check pgBackRest
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster check

# Check archive status
psql -c "SELECT * FROM pg_stat_archiver;"
```

### Certificate Issues
```bash
# Check expiry
openssl x509 -in /etc/etcd/ssl/<hostname>.crt -noout -dates

# Regenerate
ansible-playbook -i local/inventory.yml playbooks/site.yml --tags etcd
```

See `docs/TROUBLESHOOTING.md` for comprehensive diagnosis and resolution procedures.

## Development Notes

- **Repository**: https://github.com/abuango/percona-pg-cluster-ansible
- OS Support: Debian/Ubuntu (primary), RHEL/Rocky (secondary)
- PostgreSQL Version: 18 (Percona Distribution)
- Ansible Version: 2.9+
- Certificates auto-generated and valid for 1 year (CA for 10 years)
- etcd timing: 250ms heartbeat, 2500ms election (10:1 ratio)
- pgBackRest uses SSH protocol by default (set `pgbackrest_protocol: tls` for TLS mode)
- HAProxy role includes `meta: flush_handlers` to ensure service restarts before health checks
- Use `local/` directory for deployment-specific configs (git-ignored)
