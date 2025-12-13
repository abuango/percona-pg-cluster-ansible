# Getting Started Guide

This guide walks you through deploying a production-grade PostgreSQL High Availability cluster from scratch. By the end, you'll have a fully operational cluster with automatic failover, load balancing, and backups.

## Table of Contents

1. [Prerequisites](#prerequisites)
2. [Server Preparation](#server-preparation)
3. [Initial Setup](#initial-setup)
4. [Configure Credentials](#configure-credentials)
5. [Configure Inventory](#configure-inventory)
6. [Deploy the Cluster](#deploy-the-cluster)
7. [Verify the Deployment](#verify-the-deployment)
8. [Connect Your Application](#connect-your-application)
9. [Enable Monitoring (Optional)](#enable-monitoring-optional)
10. [Next Steps](#next-steps)

---

## Prerequisites

### Required Servers

For a minimal production deployment, you need **9 servers**:

| Role | Count | Minimum Specs | Purpose |
|------|-------|---------------|---------|
| etcd | 3 | 2 CPU, 4GB RAM, 20GB SSD | Cluster consensus |
| PostgreSQL | 3 | 4 CPU, 16GB RAM, 100GB+ SSD | Database nodes |
| HAProxy | 2 | 2 CPU, 4GB RAM, 20GB SSD | Load balancing |
| Backup | 1 | 2 CPU, 4GB RAM, 500GB+ HDD/SSD | Backup storage |

**Optional**: 1 additional server for PMM monitoring (2 CPU, 4GB RAM, 100GB SSD)

### Network Requirements

- All servers must be able to communicate over a **private network**
- SSH access from your workstation to all servers (port 22)
- Servers should have static private IPs

### Required Ports (Internal Network)

| Port | Service | Direction |
|------|---------|-----------|
| 2379-2380 | etcd | etcd nodes ↔ all |
| 5432 | PostgreSQL | HAProxy → PostgreSQL |
| 6432 | PgBouncer | HAProxy → PostgreSQL |
| 7000 | HAProxy Stats | Admin access |
| 8008 | Patroni API | All cluster nodes |
| 22 | SSH | Backup server ↔ PostgreSQL |

### Workstation Requirements

- Ansible 2.9+ installed
- SSH key pair for server access
- Git

---

## Server Preparation

### 1. Provision Servers

Create your servers using your preferred cloud provider or on-premises infrastructure. Supported operating systems:

- **Debian 11/12** (recommended)
- **Ubuntu 20.04/22.04/24.04**
- **RHEL 8/9, Rocky Linux 8/9, AlmaLinux 8/9**

### 2. Configure SSH Access

Ensure you can SSH into all servers as root (or a user with sudo privileges):

```bash
# Test SSH access to each server
ssh root@<server-ip> "hostname"
```

### 3. Note IP Addresses

For each server, record both:
- **Public IP**: For SSH access from your workstation
- **Private IP**: For internal cluster communication

Example:
```
etcd1:    public=203.0.113.10  private=10.0.1.10
etcd2:    public=203.0.113.11  private=10.0.1.11
etcd3:    public=203.0.113.12  private=10.0.1.12
pg1:      public=203.0.113.20  private=10.0.1.20
pg2:      public=203.0.113.21  private=10.0.1.21
pg3:      public=203.0.113.22  private=10.0.1.22
haproxy1: public=203.0.113.30  private=10.0.1.30
haproxy2: public=203.0.113.31  private=10.0.1.31
backup1:  public=203.0.113.40  private=10.0.1.40
```

---

## Initial Setup

### 1. Clone the Repository

```bash
git clone https://github.com/abuango/percona-pg-cluster-ansible.git
cd percona-pg-cluster-ansible
```

### 2. Install Ansible

**macOS:**
```bash
brew install ansible
```

**Ubuntu/Debian:**
```bash
sudo apt update
sudo apt install ansible
```

**RHEL/CentOS:**
```bash
sudo dnf install ansible-core
```

### 3. Install Ansible Collections

```bash
ansible-galaxy collection install -r requirements.yml
```

---

## Configure Credentials

All sensitive credentials are managed through environment variables, keeping the repository safe for version control.

### 1. Create Your Environment File

```bash
cp .env.example .env
```

### 2. Generate and Set Passwords

Edit `.env` and fill in all required passwords:

```bash
# Generate secure passwords (run these commands)
openssl rand -base64 24  # Use for PG_SUPERUSER_PASSWORD
openssl rand -base64 24  # Use for PG_REPLICATION_PASSWORD
openssl rand -base64 24  # Use for PATRONI_API_PASSWORD
openssl rand -base64 24  # Use for HAPROXY_STATS_PASSWORD
openssl rand -base64 6   # Use for KEEPALIVED_AUTH_PASS (max 8 chars!)
openssl rand -base64 24  # Use for ETCD_ROOT_PASSWORD
```

Edit `.env`:
```bash
# Required credentials - fill these in!
PG_SUPERUSER_PASSWORD=your_generated_password_here
PG_REPLICATION_PASSWORD=your_generated_password_here
PATRONI_API_PASSWORD=your_generated_password_here
HAPROXY_STATS_PASSWORD=your_generated_password_here
KEEPALIVED_AUTH_PASS=8charmax
ETCD_ROOT_PASSWORD=your_generated_password_here
```

### 3. Load Environment Variables

```bash
set -a; source .env; set +a
```

### 4. Validate Configuration

```bash
./scripts/validate-env.sh
```

You should see all green checkmarks. If any are missing, edit `.env` and re-source it.

---

## Configure Inventory

Use the `local/` directory for your deployment-specific configuration (git-ignored for security):

```bash
# Set up local customizations
cp local/inventory.yml.example local/inventory.yml
cp local/vars.yml.example local/vars.yml
mv .env local/.env  # Move credentials to local directory
```

Edit `local/inventory.yml` with your server IP addresses:

```yaml
---
all:
  children:
    # etcd cluster (3 nodes minimum)
    etcd_cluster:
      hosts:
        etcd1:
          ansible_host: 203.0.113.10    # Public IP for SSH
          private_ip: 10.0.1.10         # Private IP for cluster
          etcd_name: etcd1
        etcd2:
          ansible_host: 203.0.113.11
          private_ip: 10.0.1.11
          etcd_name: etcd2
        etcd3:
          ansible_host: 203.0.113.12
          private_ip: 10.0.1.12
          etcd_name: etcd3

    # PostgreSQL cluster (3 nodes minimum)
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

    # HAProxy load balancers (2 nodes minimum)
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

    # Backup server
    backup_servers:
      hosts:
        backup1:
          ansible_host: 203.0.113.40
          private_ip: 10.0.1.40

  vars:
    ansible_user: root
    ansible_python_interpreter: /usr/bin/python3
```

### Configure Application Access (Optional but Recommended)

Edit `group_vars/all/main.yml` and configure which networks can connect to PostgreSQL:

```yaml
# Application subnets allowed to connect to PostgreSQL
app_subnets:
  - "10.0.0.0/8"      # Your application servers
  - "192.168.1.0/24"  # Additional network
```

---

## Deploy the Cluster

### 1. Load Credentials

```bash
set -a; source local/.env; set +a
```

### 2. Test Connectivity

Verify Ansible can reach all servers:

```bash
ansible -i local/inventory.yml all -m ping
```

All servers should return `SUCCESS`.

### 3. Deploy Everything

Run the full deployment:

```bash
ansible-playbook -i local/inventory.yml playbooks/site.yml
```

Or with custom variable overrides:

```bash
ansible-playbook -i local/inventory.yml playbooks/site.yml -e @local/vars.yml
```

This will take 15-30 minutes and will:
1. Configure base system on all nodes
2. Deploy etcd cluster with TLS
3. Deploy PostgreSQL with Patroni
4. Configure streaming replication
5. Set up HAProxy load balancers
6. Configure pgBackRest backups

### Troubleshooting Deployment

If the playbook fails:

1. **Read the error message** - it usually indicates the problem
2. **Re-run with verbose mode**: `ansible-playbook ... -vvv`
3. **Run specific tags** to fix one component:
   ```bash
   # Re-run just etcd
   ansible-playbook -i local/inventory.yml playbooks/site.yml --tags etcd

   # Re-run just PostgreSQL/Patroni
   ansible-playbook -i local/inventory.yml playbooks/site.yml --tags patroni
   ```

---

## Verify the Deployment

### 1. Check Cluster Status

SSH into any PostgreSQL node and check Patroni:

```bash
ssh root@<pg1-ip>
patronictl -c /etc/patroni/patroni.yml list
```

Expected output:
```
+ Cluster: postgres_ha_cluster ----+---------+---------+----+-----------+
| Member | Host       | Role    | State   | TL | Lag in MB |
+--------+------------+---------+---------+----+-----------+
| pg1    | 10.0.1.20  | Leader  | running |  1 |           |
| pg2    | 10.0.1.21  | Replica | running |  1 |         0 |
| pg3    | 10.0.1.22  | Replica | running |  1 |         0 |
+--------+------------+---------+---------+----+-----------+
```

### 2. Check etcd Health

```bash
ssh root@<etcd1-ip>
source /etc/profile.d/etcdctl.sh
etcdctl endpoint health --cluster
```

Expected output:
```
https://10.0.1.10:2379 is healthy
https://10.0.1.11:2379 is healthy
https://10.0.1.12:2379 is healthy
```

### 3. Check HAProxy

Access the HAProxy stats dashboard:
- URL: `http://<haproxy1-ip>:7000/haproxy?stats`
- Username: `admin`
- Password: (your HAPROXY_STATS_PASSWORD)

You should see green status for PostgreSQL backends.

### 4. Test Database Connection

Connect through HAProxy:

```bash
# Read/Write (primary)
psql -h <haproxy1-ip> -p 5432 -U postgres -d postgres

# Read-Only (replicas)
psql -h <haproxy1-ip> -p 5433 -U postgres -d postgres
```

### 5. Verify Backups

Check backup configuration:

```bash
ssh root@<backup1-ip>
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster info
```

---

## Connect Your Application

### Connection Strings

**Read/Write (Primary)**:
```
postgresql://username:password@<haproxy-ip>:5432/database
```

**Read-Only (Replicas)**:
```
postgresql://username:password@<haproxy-ip>:5433/database
```

### Create an Application User

```bash
ansible-playbook -i local/inventory.yml playbooks/create-user.yml \
  -e "username=myapp" \
  -e "password=secure_password_here" \
  -e "database=myapp_db"
```

This creates:
- A PostgreSQL user `myapp`
- A database `myapp_db` owned by `myapp`
- Grants all privileges on the database

### Connection Pool (PgBouncer)

If you enabled PgBouncer in `group_vars/all/main.yml`:

```yaml
pgbouncer_enabled: true
```

Connect on port 6432 instead:
```
postgresql://username:password@<haproxy-ip>:6432/database
```

---

## Enable Monitoring (Optional)

PMM (Percona Monitoring and Management) provides comprehensive monitoring with pre-built dashboards for PostgreSQL.

### 1. Add Monitoring Server to Inventory

Edit `local/inventory.yml`:

```yaml
    # Add after backup_servers section
    monitoring_servers:
      hosts:
        monitoring1:
          ansible_host: 203.0.113.50    # Your monitoring server
          private_ip: 10.0.1.50
```

### 2. Configure PMM Credentials

Edit `.env` and add:
```bash
PMM_ADMIN_PASSWORD=your_secure_password
PMM_POSTGRES_PASSWORD=your_secure_password
```

Reload environment:
```bash
set -a; source .env; set +a
```

### 3. Enable PMM

Edit `group_vars/all/main.yml`:
```yaml
pmm_enabled: true
```

### 4. Deploy Monitoring

```bash
# Deploy PMM Server and all clients
ansible-playbook -i local/inventory.yml playbooks/deploy-monitoring.yml
```

### 5. Access PMM

- **URL**: `https://<monitoring1-ip>:443`
- **Username**: `admin`
- **Password**: (your PMM_ADMIN_PASSWORD)

PMM will monitor:
- PostgreSQL query performance and replication
- HAProxy connections and backends
- System metrics (CPU, memory, disk, network) on all nodes

---

## Next Steps

### Regular Operations

**Run a backup:**
```bash
ansible-playbook -i local/inventory.yml playbooks/backup.yml
```

**Planned failover:**
```bash
ansible-playbook -i local/inventory.yml playbooks/switchover.yml -e target_node=pg2
```

**Check cluster health:**
```bash
ansible-playbook -i local/inventory.yml playbooks/cluster-status.yml
```

### Documentation

- [Technology Primer](TECHNOLOGY_PRIMER.md) - Deep dive into each component
- [Secrets Management](SECRETS_MANAGEMENT.md) - Credential handling and CI/CD setup
- [Reference Setups](REFERENCE_SETUPS.md) - Hardware recommendations by workload
- [Troubleshooting](TROUBLESHOOTING.md) - Common issues and solutions

### Configuration Tuning

Review and adjust settings in:
- `group_vars/all/main.yml` - Global cluster settings
- `group_vars/postgres_cluster.yml` - PostgreSQL tuning parameters

### Production Checklist

Before going to production:

- [ ] Set strong, unique passwords for all services
- [ ] Configure `app_subnets` to restrict database access
- [ ] Enable cloud backup (S3/GCS/Azure) for offsite storage
- [ ] Set up monitoring alerts in PMM
- [ ] Test failover procedure with `playbooks/switchover.yml`
- [ ] Document your runbook for on-call procedures
- [ ] Schedule regular backup verification with `playbooks/verify-backup.yml`

---

## Quick Reference

### Essential Commands

```bash
# Check cluster status
patronictl -c /etc/patroni/patroni.yml list

# Planned failover
patronictl -c /etc/patroni/patroni.yml switchover

# Check backup status
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster info

# Check etcd health
source /etc/profile.d/etcdctl.sh && etcdctl endpoint health --cluster

# View HAProxy backends
echo "show stat" | socat stdio /run/haproxy/admin.sock | cut -d',' -f1,2,18
```

### Port Reference

| Port | Service | Connect From |
|------|---------|--------------|
| 5432 | PostgreSQL (R/W) | Application |
| 5433 | PostgreSQL (R/O) | Application |
| 6432 | PgBouncer | Application |
| 7000 | HAProxy Stats | Admin |
| 443 | PMM Dashboard | Admin |

### Support

- Review [Troubleshooting Guide](TROUBLESHOOTING.md) for common issues
- Check component logs: `journalctl -u <service> -f`
- For Patroni issues: `journalctl -u patroni -n 100`
