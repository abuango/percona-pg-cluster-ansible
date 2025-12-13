# Reference Setups and Hardware Recommendations

This guide provides hardware recommendations for different workload sizes and use cases.

## Quick Reference

| Setup | PostgreSQL Nodes | etcd Nodes | HAProxy Nodes | Backup Server | Total Servers |
|-------|------------------|------------|---------------|---------------|---------------|
| Development | 2 | 3 (shared) | 1 | 1 (shared) | 3 |
| Small Production | 3 | 3 | 2 | 1 | 9 |
| Medium Production | 3 | 3 | 2 | 1 | 9 |
| Large Production | 5 | 5 | 3 | 2 | 15 |
| Enterprise | 5+ | 5 | 3+ | 2+ | 15+ |

---

## Setup 1: Development / Testing

**Use Case:** Local development, CI/CD testing, proof of concept

**Workload Profile:**
- Connections: < 50 concurrent
- Database size: < 50 GB
- Transactions: < 100 TPS
- Availability: Best effort (minutes of downtime acceptable)

### Server Specifications

| Role | Count | vCPU | RAM | Storage | Notes |
|------|-------|------|-----|---------|-------|
| PostgreSQL + etcd | 2 | 2 | 4 GB | 100 GB SSD | Co-located for cost savings |
| etcd (tiebreaker) | 1 | 1 | 1 GB | 20 GB SSD | Minimal spec for quorum |
| HAProxy + Backup | 1 | 1 | 2 GB | 200 GB HDD | Combined role |

**Total:** 3 servers, 6 vCPU, 11 GB RAM

### Configuration Adjustments

```yaml
# group_vars/all.yml
patroni_memory_limit: "2G"
etcd_memory_limit: "512M"

# group_vars/postgres_cluster.yml
patroni_dcs:
  postgresql:
    parameters:
      shared_buffers: "512MB"
      effective_cache_size: "1536MB"
      work_mem: "16MB"
      maintenance_work_mem: "128MB"
      max_connections: 100
      max_wal_size: "2GB"
```

### Inventory Example

```yaml
# Development setup - etcd co-located (NOT for production!)
all:
  children:
    etcd_cluster:
      hosts:
        dev1:
          ansible_host: 10.0.1.1
          etcd_name: etcd1
        dev2:
          ansible_host: 10.0.1.2
          etcd_name: etcd2
        dev3:
          ansible_host: 10.0.1.3
          etcd_name: etcd3

    postgres_cluster:
      hosts:
        dev1:
          patroni_name: pg1
        dev2:
          patroni_name: pg2

    haproxy_nodes:
      hosts:
        dev3:
          keepalived_priority: 100
          keepalived_state: MASTER

    backup_servers:
      hosts:
        dev3:
```

> **Warning:** This setup co-locates services and is NOT suitable for production. A PostgreSQL failure could take down etcd, causing cluster-wide issues.

---

## Setup 2: Small Production

**Use Case:** Small SaaS applications, internal tools, departmental databases

**Workload Profile:**
- Connections: 50-200 concurrent
- Database size: 50-200 GB
- Transactions: 100-500 TPS
- Availability: 99.9% (< 9 hours downtime/year)

### Server Specifications

| Role | Count | vCPU | RAM | Storage | IOPS | Notes |
|------|-------|------|-----|---------|------|-------|
| PostgreSQL | 3 | 4 | 16 GB | 500 GB NVMe | 3,000 | Dedicated data disk |
| etcd | 3 | 2 | 4 GB | 50 GB SSD | 1,000 | Low latency critical |
| HAProxy | 2 | 2 | 4 GB | 50 GB SSD | - | Stateless |
| Backup | 1 | 2 | 8 GB | 2 TB HDD | - | 4x database size |

**Total:** 9 servers, 26 vCPU, 68 GB RAM

### Configuration

```yaml
# group_vars/all.yml
patroni_memory_limit: "12G"
patroni_nofile_limit: 65536
etcd_memory_limit: "2G"

pgbouncer_enabled: true
pgbouncer_max_client_conn: 500
pgbouncer_default_pool_size: 20

# group_vars/postgres_cluster.yml
patroni_dcs:
  postgresql:
    parameters:
      shared_buffers: "4GB"           # 25% of RAM
      effective_cache_size: "12GB"    # 75% of RAM
      work_mem: "32MB"
      maintenance_work_mem: "512MB"
      max_connections: 200
      max_wal_size: "4GB"
      checkpoint_completion_target: 0.9
      random_page_cost: 1.1           # For SSD
      effective_io_concurrency: 200   # For SSD
```

### Cloud Instance Recommendations

| Provider | PostgreSQL | etcd | HAProxy |
|----------|------------|------|---------|
| AWS | r6i.xlarge | t3.medium | t3.medium |
| GCP | n2-highmem-4 | e2-medium | e2-medium |
| Azure | E4s_v5 | B2ms | B2ms |

---

## Setup 3: Medium Production

**Use Case:** E-commerce, financial applications, multi-tenant SaaS

**Workload Profile:**
- Connections: 200-1,000 concurrent
- Database size: 200 GB - 1 TB
- Transactions: 500-2,000 TPS
- Availability: 99.95% (< 4.5 hours downtime/year)

### Server Specifications

| Role | Count | vCPU | RAM | Storage | IOPS | Notes |
|------|-------|------|-----|---------|------|-------|
| PostgreSQL | 3 | 8 | 64 GB | 2 TB NVMe | 10,000 | RAID 10 recommended |
| etcd | 3 | 4 | 8 GB | 100 GB NVMe | 3,000 | Dedicated disk for WAL |
| HAProxy | 2 | 4 | 8 GB | 100 GB SSD | - | Can handle 50k+ conn |
| Backup | 1 | 4 | 16 GB | 8 TB HDD | - | RAID for reliability |

**Total:** 9 servers, 48 vCPU, 224 GB RAM

### Configuration

```yaml
# group_vars/all.yml
patroni_memory_limit: "56G"
patroni_nofile_limit: 131072
etcd_memory_limit: "4G"

pgbouncer_enabled: true
pgbouncer_max_client_conn: 2000
pgbouncer_default_pool_size: 50
pgbouncer_reserve_pool_size: 10

haproxy_maxconn: 5000
haproxy_server_maxconn: 200

# group_vars/postgres_cluster.yml
patroni_dcs:
  postgresql:
    parameters:
      shared_buffers: "16GB"          # 25% of RAM
      effective_cache_size: "48GB"    # 75% of RAM
      work_mem: "64MB"
      maintenance_work_mem: "2GB"
      max_connections: 300
      max_wal_size: "8GB"
      min_wal_size: "2GB"
      checkpoint_completion_target: 0.9
      random_page_cost: 1.1
      effective_io_concurrency: 200
      max_worker_processes: 8
      max_parallel_workers_per_gather: 4
      max_parallel_workers: 8
      max_parallel_maintenance_workers: 4
      huge_pages: "try"
```

### Cloud Instance Recommendations

| Provider | PostgreSQL | etcd | HAProxy |
|----------|------------|------|---------|
| AWS | r6i.2xlarge | m6i.large | c6i.xlarge |
| GCP | n2-highmem-8 | n2-standard-4 | c2-standard-4 |
| Azure | E8s_v5 | D4s_v5 | F4s_v2 |

### Additional Recommendations

1. **Enable synchronous replication** for critical data:
   ```yaml
   patroni_dcs:
     synchronous_mode: true
     synchronous_mode_strict: false  # Allow async if all sync replicas fail
   ```

2. **Use read replicas** for reporting queries:
   - Connect to port 5433 for load-balanced read-only queries

3. **Enable connection pooling** - Essential at this scale

---

## Setup 4: Large Production

**Use Case:** High-traffic web applications, real-time analytics, large SaaS platforms

**Workload Profile:**
- Connections: 1,000-5,000 concurrent
- Database size: 1-10 TB
- Transactions: 2,000-10,000 TPS
- Availability: 99.99% (< 53 minutes downtime/year)

### Server Specifications

| Role | Count | vCPU | RAM | Storage | IOPS | Notes |
|------|-------|------|-----|---------|------|-------|
| PostgreSQL | 5 | 16 | 128 GB | 4 TB NVMe | 20,000+ | 2 sync replicas |
| etcd | 5 | 4 | 16 GB | 200 GB NVMe | 5,000 | 5 nodes for safety |
| HAProxy | 3 | 8 | 16 GB | 100 GB SSD | - | Active-active |
| Backup Primary | 1 | 8 | 32 GB | 20 TB | - | Fast incremental |
| Backup Secondary | 1 | 4 | 16 GB | 20 TB | - | Geo-redundant |

**Total:** 15 servers, 112 vCPU, 480 GB RAM

### Configuration

```yaml
# group_vars/all.yml
patroni_memory_limit: "112G"
patroni_nofile_limit: 262144
etcd_memory_limit: "8G"

pgbouncer_enabled: true
pgbouncer_max_client_conn: 10000
pgbouncer_default_pool_size: 100
pgbouncer_reserve_pool_size: 25
pgbouncer_pool_mode: "transaction"  # Required for this scale

haproxy_maxconn: 20000
haproxy_server_maxconn: 500

# Cloud backup for disaster recovery
pgbackrest_cloud_enabled: true
pgbackrest_s3_bucket: "mycompany-postgres-backups"
pgbackrest_s3_region: "us-east-1"

# group_vars/postgres_cluster.yml
patroni_dcs:
  synchronous_mode: true
  synchronous_mode_strict: true    # Never lose data
  synchronous_node_count: 2        # 2 sync replicas
  postgresql:
    parameters:
      shared_buffers: "32GB"
      effective_cache_size: "96GB"
      work_mem: "128MB"
      maintenance_work_mem: "4GB"
      max_connections: 500
      max_wal_size: "16GB"
      min_wal_size: "4GB"
      wal_buffers: "64MB"
      checkpoint_completion_target: 0.9
      random_page_cost: 1.1
      effective_io_concurrency: 200
      max_worker_processes: 16
      max_parallel_workers_per_gather: 8
      max_parallel_workers: 16
      max_parallel_maintenance_workers: 8
      huge_pages: "on"
      wal_compression: "zstd"
```

### Cloud Instance Recommendations

| Provider | PostgreSQL | etcd | HAProxy |
|----------|------------|------|---------|
| AWS | r6i.4xlarge | m6i.xlarge | c6i.2xlarge |
| GCP | n2-highmem-16 | n2-standard-4 | c2-standard-8 |
| Azure | E16s_v5 | D4s_v5 | F8s_v2 |

### Architecture Enhancements

1. **Geographic distribution:**
   - Place replicas in different availability zones
   - Use async replica in different region for DR

2. **Dedicated WAL disk:**
   ```yaml
   # Separate disk for WAL (if supported)
   patroni_dcs:
     postgresql:
       parameters:
         wal_directory: "/data/pg_wal"
   ```

3. **Connection architecture:**
   ```
   App → PgBouncer (6432) → HAProxy (5432) → PostgreSQL
   ```

---

## Setup 5: Enterprise / Mission Critical

**Use Case:** Banking, healthcare, telecommunications, large enterprise

**Workload Profile:**
- Connections: 5,000+ concurrent
- Database size: 10+ TB
- Transactions: 10,000+ TPS
- Availability: 99.999% (< 5 minutes downtime/year)

### Server Specifications

| Role | Count | vCPU | RAM | Storage | Notes |
|------|-------|------|-----|---------|-------|
| PostgreSQL Primary | 1 | 32+ | 256+ GB | 10+ TB NVMe | Bare metal preferred |
| PostgreSQL Sync Replicas | 2 | 32+ | 256+ GB | 10+ TB NVMe | Same spec as primary |
| PostgreSQL Async Replicas | 2+ | 16+ | 128+ GB | 10+ TB NVMe | Read scaling |
| etcd | 5 | 8 | 32 GB | 500 GB NVMe | Dedicated hardware |
| HAProxy | 3+ | 16 | 32 GB | 200 GB SSD | Kernel tuning |
| Backup (Local) | 2 | 16 | 64 GB | 50+ TB | RAID 6 |
| Backup (Remote) | 1+ | 8 | 32 GB | 50+ TB | Different datacenter |

### Configuration

```yaml
# group_vars/all.yml
patroni_memory_limit: "220G"
patroni_nofile_limit: 524288
etcd_memory_limit: "16G"

# Enterprise PgBouncer settings
pgbouncer_enabled: true
pgbouncer_max_client_conn: 50000
pgbouncer_default_pool_size: 200
pgbouncer_reserve_pool_size: 50
pgbouncer_pool_mode: "transaction"
pgbouncer_max_db_connections: 1000

# Multi-region backup
pgbackrest_cloud_enabled: true
pgbackrest_s3_bucket: "enterprise-pg-backups-primary"

# group_vars/postgres_cluster.yml
patroni_dcs:
  synchronous_mode: true
  synchronous_mode_strict: true
  synchronous_node_count: 2
  maximum_lag_on_failover: 0        # Zero data loss
  postgresql:
    parameters:
      shared_buffers: "64GB"
      effective_cache_size: "192GB"
      work_mem: "256MB"
      maintenance_work_mem: "8GB"
      max_connections: 1000
      max_wal_size: "32GB"
      min_wal_size: "8GB"
      wal_buffers: "128MB"
      checkpoint_completion_target: 0.95
      checkpoint_timeout: "15min"
      random_page_cost: 1.0
      effective_io_concurrency: 300
      max_worker_processes: 32
      max_parallel_workers_per_gather: 16
      max_parallel_workers: 32
      max_parallel_maintenance_workers: 16
      huge_pages: "on"
      wal_compression: "zstd"
      full_page_writes: "on"
      wal_log_hints: "on"
      track_io_timing: "on"
      track_functions: "all"
```

### Enterprise Requirements

1. **Bare metal servers** - Avoid noisy neighbor issues
2. **Dedicated network** - 10+ Gbps between nodes
3. **Enterprise storage** - SAN/NVMe with guaranteed IOPS
4. **Multiple datacenters** - Async replica in DR site
5. **24/7 monitoring** - Prometheus, Grafana, PagerDuty
6. **Automated runbooks** - For common failure scenarios

---

## Storage Guidelines

### PostgreSQL Data

| Database Size | Recommended Storage | Type | IOPS Target |
|---------------|--------------------|----- |-------------|
| < 100 GB | 3x database size | SSD | 1,000+ |
| 100 GB - 1 TB | 2.5x database size | NVMe | 5,000+ |
| 1 TB - 10 TB | 2x database size | NVMe | 10,000+ |
| > 10 TB | 1.5x database size | NVMe/SAN | 20,000+ |

### WAL Storage

- **Size:** 2x `max_wal_size` minimum
- **Type:** NVMe preferred (sequential write heavy)
- **Separate disk:** Recommended for > 1,000 TPS

### Backup Storage

| Database Size | Local Backup | Cloud Backup |
|---------------|-------------|--------------|
| < 100 GB | 5x database size | Same |
| 100 GB - 1 TB | 4x database size | Same |
| > 1 TB | 3x database size | 2x database size |

### etcd Storage

- **Size:** 20 GB minimum, 200 GB for large clusters
- **Type:** NVMe strongly recommended
- **Latency:** < 10ms write latency critical

---

## Network Requirements

### Bandwidth

| Setup | Internal Network | External (Backup) |
|-------|-----------------|-------------------|
| Small | 1 Gbps | 100 Mbps |
| Medium | 10 Gbps | 1 Gbps |
| Large | 10 Gbps | 10 Gbps |
| Enterprise | 25+ Gbps | 10 Gbps |

### Latency Requirements

| Component | Maximum Latency | Recommended |
|-----------|----------------|-------------|
| PostgreSQL ↔ etcd | < 10 ms | < 2 ms |
| PostgreSQL ↔ PostgreSQL | < 5 ms | < 1 ms |
| HAProxy ↔ PostgreSQL | < 5 ms | < 1 ms |
| etcd ↔ etcd | < 10 ms | < 2 ms |

### Ports Summary

```
PostgreSQL nodes:
  - 5432: PostgreSQL
  - 6432: PgBouncer (if enabled)
  - 8008: Patroni REST API
  - 8432: pgBackRest TLS

etcd nodes:
  - 2379: etcd client
  - 2380: etcd peer

HAProxy nodes:
  - 5432: Primary (R/W)
  - 5433: Replicas (R/O)
  - 7000: Stats UI
  - 8080: Health check

Backup server:
  - 8432: pgBackRest TLS
```

---

## Cost Estimates (Monthly)

### AWS (us-east-1)

| Setup | Compute | Storage | Network | Total |
|-------|---------|---------|---------|-------|
| Development | $150 | $50 | $20 | ~$220 |
| Small Production | $1,200 | $400 | $100 | ~$1,700 |
| Medium Production | $3,500 | $1,500 | $300 | ~$5,300 |
| Large Production | $12,000 | $5,000 | $1,000 | ~$18,000 |

### GCP (us-central1)

| Setup | Compute | Storage | Network | Total |
|-------|---------|---------|---------|-------|
| Development | $140 | $45 | $15 | ~$200 |
| Small Production | $1,100 | $350 | $80 | ~$1,530 |
| Medium Production | $3,200 | $1,300 | $250 | ~$4,750 |
| Large Production | $11,000 | $4,500 | $800 | ~$16,300 |

*Estimates based on on-demand pricing. Reserved instances can reduce costs by 30-60%.*

---

## Scaling Recommendations

### When to Scale Up (Vertical)

- CPU consistently > 70%
- Memory pressure (swapping)
- Disk IOPS at limit
- Query latency increasing

### When to Scale Out (Horizontal)

- Read queries > 70% of workload
- Connection count approaching limits
- Need geographic distribution
- Backup impacting primary performance

### Adding Read Replicas

```yaml
# Add to inventory/hosts.yml
postgres_cluster:
  hosts:
    # ... existing nodes ...
    pg4:
      ansible_host: 10.0.2.4
      patroni_name: pg4
      # Optional: tag as read-only
      replica_only: true
```

```bash
# Deploy new replica
ansible-playbook -i inventory/hosts.yml playbooks/deploy-postgres.yml -l pg4
```

---

## Checklist Before Production

### Hardware
- [ ] SSDs/NVMe for all database storage
- [ ] Dedicated disk for WAL (medium+ setups)
- [ ] Network bandwidth verified
- [ ] Latency between nodes < 5ms

### Configuration
- [ ] All default passwords changed
- [ ] `app_subnets` configured correctly
- [ ] TLS enabled for all components
- [ ] Resource limits set appropriately
- [ ] Backup retention configured

### Operations
- [ ] Backup schedule configured
- [ ] Backup verification automated
- [ ] Monitoring and alerting setup
- [ ] Runbooks documented
- [ ] DR procedure tested

### Security
- [ ] Firewall rules applied
- [ ] SSH key-only authentication
- [ ] Audit logging enabled
- [ ] Certificate expiry monitoring
