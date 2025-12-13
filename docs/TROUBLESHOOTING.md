# Troubleshooting Guide

Comprehensive guide for diagnosing and resolving issues in the Percona PostgreSQL HA cluster.

## Table of Contents

1. [Quick Diagnostics](#quick-diagnostics)
2. [Cluster State Issues](#cluster-state-issues)
3. [etcd Problems](#etcd-problems)
4. [Patroni Issues](#patroni-issues)
5. [PostgreSQL Problems](#postgresql-problems)
6. [Replication Issues](#replication-issues)
7. [HAProxy Problems](#haproxy-problems)
8. [Keepalived/VIP Issues](#keepalivevip-issues)
9. [PgBouncer Problems](#pgbouncer-problems)
10. [Backup Issues (pgBackRest)](#backup-issues-pgbackrest)
11. [TLS/Certificate Problems](#tlscertificate-problems)
12. [Performance Issues](#performance-issues)
13. [Network Problems](#network-problems)
14. [Recovery Procedures](#recovery-procedures)

---

## Quick Diagnostics

### Overall Cluster Health Check

Run this on any PostgreSQL node:

```bash
# Check Patroni cluster status
patronictl -c /etc/patroni/patroni.yml list

# Expected output:
# + Cluster: postgres_ha_cluster ----+---------+---------+----+-----------+
# | Member | Host      | Role    | State   | TL | Lag in MB |
# +--------+-----------+---------+---------+----+-----------+
# | pg1    | 10.0.2.1  | Leader  | running |  5 |           |
# | pg2    | 10.0.2.2  | Replica | running |  5 |         0 |
# | pg3    | 10.0.2.3  | Replica | running |  5 |         0 |
# +--------+-----------+---------+---------+----+-----------+
```

### Service Status Dashboard

```bash
# Run on each node type:

# PostgreSQL nodes
systemctl status patroni pgbouncer

# etcd nodes
systemctl status etcd

# HAProxy nodes
systemctl status haproxy keepalived
```

### Quick Health Commands

```bash
# etcd cluster health (on etcd node)
source /etc/profile.d/etcdctl.sh
etcdctl endpoint health --cluster

# HAProxy backend status
echo "show stat" | socat stdio /run/haproxy/admin.sock | grep -E "postgres|UP|DOWN"

# PostgreSQL connectivity test
psql -h <VIP> -p 5432 -U postgres -c "SELECT 1"

# Check replication lag
psql -h <VIP> -p 5432 -U postgres -c "SELECT client_addr, state, sent_lsn, write_lsn, flush_lsn, replay_lsn,
       pg_wal_lsn_diff(sent_lsn, replay_lsn) AS lag_bytes
FROM pg_stat_replication;"
```

---

## Cluster State Issues

### Problem: No Leader in Cluster

**Symptoms:**
- `patronictl list` shows no Leader
- Applications cannot connect for writes
- All nodes show as "Replica" or have no role

**Diagnosis:**

```bash
# Check each node's Patroni logs
journalctl -u patroni -n 100 --no-pager

# Check etcd connectivity from Patroni nodes
source /etc/profile.d/etcdctl.sh
etcdctl endpoint health --cluster

# Check if leader key exists in etcd
etcdctl get /service/postgres_ha_cluster/leader
```

**Common Causes & Solutions:**

1. **etcd cluster unhealthy**
   ```bash
   # On etcd nodes, check member status
   etcdctl member list -w table
   etcdctl endpoint status --cluster -w table

   # If etcd is down, see "etcd Problems" section
   ```

2. **All nodes failing health checks**
   ```bash
   # Check PostgreSQL status on each node
   pg_isready -h localhost -p 5432

   # Check Patroni REST API
   curl -s http://localhost:8008/patroni | jq
   ```

3. **Network partition**
   ```bash
   # Test connectivity between nodes
   ping <other-pg-node>
   nc -zv <etcd-node> 2379
   ```

**Resolution:**

```bash
# If PostgreSQL is running but Patroni lost track:
# 1. Stop Patroni on all nodes
sudo systemctl stop patroni

# 2. Clear the leader key (DANGEROUS - only if certain no real leader)
etcdctl del /service/postgres_ha_cluster/leader

# 3. Start Patroni on the node with most recent data first
sudo systemctl start patroni

# 4. Start remaining nodes
sudo systemctl start patroni
```

### Problem: Split Brain (Multiple Leaders)

**Symptoms:**
- `patronictl list` shows multiple Leaders
- Applications getting inconsistent data
- etcd shows multiple leader claims

**Immediate Action:**

```bash
# 1. STOP all application traffic immediately
# 2. Identify the "true" leader (most transactions, most recent timeline)

# On each claimed leader:
psql -c "SELECT pg_current_wal_lsn(), timeline_id FROM pg_control_checkpoint();"

# 3. Demote the incorrect leader
patronictl -c /etc/patroni/patroni.yml pause
patronictl -c /etc/patroni/patroni.yml remove <wrong-leader>
patronictl -c /etc/patroni/patroni.yml resume
```

**Root Cause Investigation:**

```bash
# Check for network issues during the incident
journalctl -u patroni --since "1 hour ago" | grep -i "timeout\|unreachable\|failed"

# Check etcd for timing issues
journalctl -u etcd --since "1 hour ago" | grep -i "election\|leader"
```

### Problem: Cluster Stuck in Maintenance Mode

**Symptoms:**
- `patronictl list` shows "Maintenance mode: on"
- No automatic failover occurring
- Manual intervention required for all changes

**Resolution:**

```bash
# Check current maintenance status
patronictl -c /etc/patroni/patroni.yml show-config | grep pause

# Resume normal operations
patronictl -c /etc/patroni/patroni.yml resume

# Verify
patronictl -c /etc/patroni/patroni.yml list
```

---

## etcd Problems

### Problem: etcd Cluster Unhealthy

**Symptoms:**
- `etcdctl endpoint health` shows unhealthy members
- Patroni logs show etcd connection errors
- Cluster operations timing out

**Diagnosis:**

```bash
# Check etcd service status
sudo systemctl status etcd
journalctl -u etcd -n 100 --no-pager

# Check cluster membership
source /etc/profile.d/etcdctl.sh
etcdctl member list -w table

# Check endpoint status
etcdctl endpoint status --cluster -w table
```

**Common Issues:**

1. **Disk I/O too slow**
   ```bash
   # Check disk latency
   iostat -x 1 5

   # etcd requires < 10ms write latency
   # Solution: Move to SSD/NVMe
   ```

2. **Clock skew between nodes**
   ```bash
   # Check time on all nodes
   date
   timedatectl status

   # Sync time
   sudo systemctl restart chronyd  # or ntpd
   ```

3. **Network latency too high**
   ```bash
   # Test latency between etcd nodes
   ping -c 10 <other-etcd-node>

   # Should be < 10ms, ideally < 2ms
   ```

### Problem: etcd Member Won't Start

**Symptoms:**
- etcd service fails to start
- Logs show "member not found" or "cluster ID mismatch"

**Resolution:**

```bash
# Check the error
journalctl -u etcd -n 50 --no-pager

# If data directory corrupted, re-add member:
# 1. Remove failed member from cluster (on healthy node)
etcdctl member remove <member-id>

# 2. Clean data directory on failed node
sudo systemctl stop etcd
sudo rm -rf /var/lib/etcd/*

# 3. Add member back (on healthy node)
etcdctl member add <node-name> --peer-urls=https://<node-ip>:2380

# 4. Update etcd config for "existing" cluster state
sudo vi /etc/etcd/etcd.conf.yaml
# Change: initial-cluster-state: existing

# 5. Start etcd
sudo systemctl start etcd
```

### Problem: etcd Out of Space

**Symptoms:**
- etcd logs show "mvcc: database space exceeded"
- All etcd operations fail

**Resolution:**

```bash
# Check current size
etcdctl endpoint status -w table

# Compact and defragment
ETCDCTL_API=3 etcdctl compact $(etcdctl endpoint status -w json | jq -r '.[0].Status.header.revision')

# Defragment each member
etcdctl defrag --cluster

# If still failing, increase quota (requires restart)
# Edit /etc/etcd/etcd.conf.yaml:
# quota-backend-bytes: 8589934592  # 8GB
sudo systemctl restart etcd
```

---

## Patroni Issues

### Problem: Patroni Won't Start

**Symptoms:**
- `systemctl status patroni` shows failed
- PostgreSQL not starting

**Diagnosis:**

```bash
# Check Patroni logs
journalctl -u patroni -n 100 --no-pager

# Common errors:
# - "unable to connect to etcd" → etcd connectivity
# - "permission denied" → file permissions
# - "postgresql.conf syntax error" → config issue
```

**Solutions by Error:**

1. **Cannot connect to etcd**
   ```bash
   # Test etcd connectivity
   curl -s --cacert /etc/etcd/ssl/ca.crt \
        --cert /etc/etcd/ssl/<hostname>-client.crt \
        --key /etc/etcd/ssl/<hostname>-client.key \
        https://<etcd-host>:2379/health

   # Check certificate paths in /etc/patroni/patroni.yml
   ```

2. **Permission denied on data directory**
   ```bash
   # Fix ownership
   sudo chown -R postgres:postgres /var/lib/postgresql/18/main
   sudo chmod 700 /var/lib/postgresql/18/main
   ```

3. **Port already in use**
   ```bash
   # Check what's using the port
   sudo ss -tlnp | grep 5432

   # Stop conflicting service
   sudo systemctl stop postgresql
   ```

### Problem: Patroni REST API Not Responding

**Symptoms:**
- Health checks failing
- HAProxy marking backends as down
- `curl http://localhost:8008/patroni` times out

**Resolution:**

```bash
# Check if Patroni is running
systemctl status patroni

# Check REST API binding
ss -tlnp | grep 8008

# Check firewall
sudo firewall-cmd --list-ports
sudo firewall-cmd --add-port=8008/tcp --permanent
sudo firewall-cmd --reload

# If TLS enabled, use https:
curl -k https://localhost:8008/patroni
```

### Problem: Failover Not Happening

**Symptoms:**
- Primary is down but no failover
- Replicas not promoting

**Diagnosis:**

```bash
# Check if maintenance mode is on
patronictl -c /etc/patroni/patroni.yml list

# Check replica eligibility
patronictl -c /etc/patroni/patroni.yml show-config | grep -A 10 "postgresql"

# Check replica lag
psql -c "SELECT pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn();"
```

**Common Causes:**

1. **maximum_lag_on_failover exceeded**
   ```bash
   # Check current lag
   patronictl -c /etc/patroni/patroni.yml list

   # If lag is too high, either:
   # - Wait for replica to catch up
   # - Lower maximum_lag_on_failover (accepts data loss risk)
   ```

2. **synchronous_mode_strict preventing failover**
   ```bash
   # Check sync replicas
   psql -c "SELECT application_name, sync_state FROM pg_stat_replication;"

   # If no sync replicas available and strict mode on,
   # temporarily disable (CAUTION - potential data loss):
   patronictl -c /etc/patroni/patroni.yml edit-config
   # Set: synchronous_mode_strict: false
   ```

---

## PostgreSQL Problems

### Problem: PostgreSQL Won't Start

**Symptoms:**
- Patroni shows "start failed"
- Database connections refused

**Diagnosis:**

```bash
# Check PostgreSQL logs
sudo tail -100 /var/log/postgresql/postgresql-18-main.log

# Or via Patroni
journalctl -u patroni | grep -i "postgres\|error\|fatal"

# Try manual start to see errors
sudo -u postgres /usr/lib/postgresql/18/bin/pg_ctl \
  -D /var/lib/postgresql/18/main start
```

**Common Issues:**

1. **Corrupted pg_control**
   ```bash
   # Check control file
   sudo -u postgres pg_controldata /var/lib/postgresql/18/main

   # If corrupted, restore from backup
   ```

2. **Shared memory issues**
   ```bash
   # Check system limits
   sysctl kernel.shmmax
   sysctl kernel.shmall

   # Increase if needed
   sudo sysctl -w kernel.shmmax=17179869184
   ```

3. **Recovery conflict**
   ```bash
   # Check if recovery.signal exists
   ls -la /var/lib/postgresql/18/main/recovery.signal

   # Check standby.signal for replica
   ls -la /var/lib/postgresql/18/main/standby.signal
   ```

### Problem: "too many connections"

**Symptoms:**
- Applications getting "FATAL: too many connections"
- `max_connections` limit reached

**Immediate Relief:**

```bash
# Check connection count
psql -c "SELECT count(*) FROM pg_stat_activity;"

# See who's connected
psql -c "SELECT usename, application_name, client_addr, count(*)
         FROM pg_stat_activity
         GROUP BY 1,2,3
         ORDER BY 4 DESC;"

# Kill idle connections older than 1 hour
psql -c "SELECT pg_terminate_backend(pid)
         FROM pg_stat_activity
         WHERE state = 'idle'
         AND query_start < now() - interval '1 hour'
         AND usename != 'postgres';"
```

**Long-term Solutions:**

1. **Enable PgBouncer**
   ```yaml
   # group_vars/all.yml
   pgbouncer_enabled: true
   pgbouncer_pool_mode: "transaction"
   pgbouncer_max_client_conn: 1000
   pgbouncer_default_pool_size: 20
   ```

2. **Increase max_connections (via Patroni)**
   ```bash
   patronictl -c /etc/patroni/patroni.yml edit-config
   # Add under postgresql.parameters:
   #   max_connections: 500

   # Requires restart
   patronictl -c /etc/patroni/patroni.yml restart postgres_ha_cluster
   ```

### Problem: "canceling statement due to conflict with recovery"

**Symptoms:**
- Queries on replicas being cancelled
- Application errors on read replicas

**Diagnosis:**

```bash
# Check for recovery conflicts
psql -c "SELECT * FROM pg_stat_database_conflicts;"
```

**Solutions:**

1. **Increase max_standby_streaming_delay**
   ```bash
   patronictl -c /etc/patroni/patroni.yml edit-config
   # Add:
   #   max_standby_streaming_delay: 60s
   ```

2. **Use hot_standby_feedback**
   ```bash
   # Already enabled by default in this setup
   # Verify:
   psql -c "SHOW hot_standby_feedback;"
   ```

---

## Replication Issues

### Problem: Replica Not Streaming

**Symptoms:**
- Replica shows "streaming" = false
- Replication lag growing
- WAL files accumulating on primary

**Diagnosis:**

```bash
# On primary - check replication slots
psql -c "SELECT slot_name, active, restart_lsn, confirmed_flush_lsn
         FROM pg_replication_slots;"

# On primary - check replication status
psql -c "SELECT client_addr, state, sent_lsn, write_lsn, flush_lsn,
                replay_lsn, sync_state
         FROM pg_stat_replication;"

# On replica - check recovery status
psql -c "SELECT pg_is_in_recovery(), pg_last_wal_receive_lsn(),
                pg_last_wal_replay_lsn();"
```

**Solutions:**

1. **Replication slot inactive**
   ```bash
   # Check if slot exists and is active
   psql -c "SELECT * FROM pg_replication_slots;"

   # If slot is inactive, Patroni should reconnect
   # Force reconnect by restarting Patroni on replica
   sudo systemctl restart patroni
   ```

2. **Network issues**
   ```bash
   # Test connectivity from replica to primary
   psql -h <primary-ip> -p 5432 -U replicator -c "SELECT 1;"

   # Check pg_hba.conf allows replication
   grep replication /var/lib/postgresql/18/main/pg_hba.conf
   ```

3. **WAL removed on primary before replica caught up**
   ```bash
   # Replica must be rebuilt
   patronictl -c /etc/patroni/patroni.yml reinit postgres_ha_cluster <replica-name>
   ```

### Problem: Replica on Wrong Timeline

**Symptoms:**
- `patronictl list` shows replica with different Timeline (TL) than leader
- Replica shows "archive recovery" state instead of "streaming"
- Large replication lag that doesn't decrease
- Patroni logs show timeline-related errors

**Diagnosis:**

```bash
# Check timeline numbers
patronictl -c /etc/patroni/patroni.yml list

# Example output showing the problem:
# | Member | Host     | Role    | State            | TL | Lag in MB |
# | pg1    | 10.0.2.1 | Leader  | running          |  6 |           |
# | pg2    | 10.0.2.2 | Replica | archive recovery |  3 |      4096 |  <- Wrong TL!
# | pg3    | 10.0.2.3 | Replica | running          |  6 |         0 |

# Check Patroni logs for errors
journalctl -u patroni -n 100 | grep -i timeline
```

**Root Cause:**

This happens when:
- A failover occurred and the replica didn't properly follow the new timeline
- The replica was offline during multiple failovers
- Network issues caused the replica to miss timeline changes

**Resolution:**

The replica must be reinitialized to sync with the current timeline:

```bash
# On the affected replica node

# 1. Stop Patroni
sudo systemctl stop patroni

# 2. Remove the data directory
sudo rm -rf /var/lib/postgresql/18/main/*

# 3. Start Patroni (will bootstrap from current leader)
sudo systemctl start patroni

# 4. Monitor the recovery
watch patronictl -c /etc/patroni/patroni.yml list
```

Alternatively, use Patroni's reinit command:

```bash
patronictl -c /etc/patroni/patroni.yml reinit postgres_ha_cluster pg2
```

**Prevention:**

- Ensure all replicas are running during planned switchovers
- Monitor replication status regularly
- Use synchronous replication for critical workloads

### Problem: High Replication Lag

**Symptoms:**
- `patronictl list` shows lag in MB
- Read queries returning stale data

**Diagnosis:**

```bash
# Check lag in bytes
psql -h <primary> -c "
SELECT client_addr,
       pg_wal_lsn_diff(sent_lsn, replay_lsn) as lag_bytes,
       pg_wal_lsn_diff(sent_lsn, replay_lsn)/1024/1024 as lag_mb
FROM pg_stat_replication;"

# Check if replica is busy
psql -h <replica> -c "SELECT * FROM pg_stat_activity WHERE state = 'active';"
```

**Solutions:**

1. **Replica CPU/IO bound**
   ```bash
   # Check system resources on replica
   top
   iostat -x 1 5

   # Consider upgrading replica hardware
   ```

2. **Long-running queries blocking replay**
   ```bash
   # Check for blocking queries on replica
   psql -h <replica> -c "
   SELECT pid, now() - query_start as duration, query
   FROM pg_stat_activity
   WHERE state = 'active'
   ORDER BY duration DESC;"

   # Cancel long queries if needed
   psql -h <replica> -c "SELECT pg_cancel_backend(<pid>);"
   ```

3. **Network bandwidth saturated**
   ```bash
   # Check network usage
   iftop -i eth0

   # Enable WAL compression
   patronictl -c /etc/patroni/patroni.yml edit-config
   # Add: wal_compression: zstd
   ```

---

## HAProxy Problems

### Problem: HAProxy Not Routing to Primary

**Symptoms:**
- Connections to port 5432 failing
- HAProxy shows no UP backends

**Diagnosis:**

```bash
# Check HAProxy status
systemctl status haproxy

# Check backend health
echo "show stat" | socat stdio /run/haproxy/admin.sock

# Check HAProxy logs
journalctl -u haproxy -n 100 --no-pager

# Manually test health check
curl -s http://<pg-node>:8008/primary
curl -s http://<pg-node>:8008/replica
```

**Solutions:**

1. **Health check endpoint not responding**
   ```bash
   # Check Patroni REST API
   curl -s http://<pg-node>:8008/patroni

   # If TLS enabled
   curl -sk https://<pg-node>:8008/patroni

   # Fix: Ensure Patroni is running
   sudo systemctl restart patroni
   ```

2. **HAProxy config error**
   ```bash
   # Validate config
   haproxy -c -f /etc/haproxy/haproxy.cfg

   # Common issues:
   # - Wrong backend IPs
   # - Incorrect health check URLs
   # - SSL settings mismatch
   ```

3. **Firewall blocking health checks**
   ```bash
   # On PostgreSQL nodes
   sudo firewall-cmd --add-port=8008/tcp --permanent
   sudo firewall-cmd --reload
   ```

### Problem: HAProxy Not Listening After Ansible Deployment

**Symptoms:**
- `wait_for` task times out waiting for port 5432
- HAProxy service shows "running" but no ports are listening
- `ss -tlnp | grep haproxy` shows nothing

**Diagnosis:**

```bash
# Check if HAProxy is really running
systemctl status haproxy

# Check listening ports
ss -tlnp | grep -E "5432|5433|7000"

# Check HAProxy config is valid
haproxy -c -f /etc/haproxy/haproxy.cfg

# Check for errors in logs
journalctl -u haproxy -n 50 --no-pager
```

**Root Cause:**

This usually happens because Ansible handlers run at the end of the play, not immediately. If the config changed but HAProxy wasn't restarted yet, the `wait_for` task times out.

**Resolution:**

1. **Restart HAProxy manually:**
   ```bash
   sudo systemctl restart haproxy
   ```

2. **Fix in Ansible role** (already done in this setup):
   The `roles/haproxy/tasks/main.yml` now includes `meta: flush_handlers` before the `wait_for` task to ensure HAProxy restarts with the new config:
   ```yaml
   - name: Flush handlers to restart HAProxy if config changed
     meta: flush_handlers

   - name: Wait for HAProxy to be ready
     wait_for:
       port: "{{ haproxy_primary_port }}"
       timeout: 60
   ```

### Problem: Connection Timeouts Through HAProxy

**Symptoms:**
- Intermittent connection failures
- "connection timeout" errors in application

**Diagnosis:**

```bash
# Check HAProxy queue
echo "show stat" | socat stdio /run/haproxy/admin.sock | grep -E "qcur|qmax"

# Check connection counts
echo "show stat" | socat stdio /run/haproxy/admin.sock | grep scur
```

**Solutions:**

1. **Increase HAProxy timeout**
   ```yaml
   # group_vars/all.yml
   haproxy_timeout_client: "60s"
   haproxy_timeout_server: "60s"
   haproxy_timeout_connect: "10s"
   ```

2. **Increase maxconn**
   ```yaml
   haproxy_maxconn: 5000
   haproxy_server_maxconn: 200
   ```

3. **Enable connection queuing**
   ```yaml
   haproxy_timeout_queue: "30s"
   ```

---

## Keepalived/VIP Issues

### Problem: VIP Not Moving on Failover

**Symptoms:**
- Primary HAProxy down but VIP still assigned
- Applications unable to connect via VIP

**Diagnosis:**

```bash
# Check keepalived status
systemctl status keepalived
journalctl -u keepalived -n 50

# Check which node has VIP
ip addr show | grep <VIP>

# On each HAProxy node
cat /var/run/keepalived.state  # if exists
```

**Solutions:**

1. **Health check script failing**
   ```bash
   # Run health check manually
   sudo /etc/keepalived/check_haproxy.sh
   echo $?  # Should be 0 if healthy

   # Check script permissions
   ls -la /etc/keepalived/check_haproxy.sh
   # Must be executable
   ```

2. **VRRP communication blocked**
   ```bash
   # Keepalived uses multicast 224.0.0.18 on protocol 112
   # Check firewall
   sudo firewall-cmd --add-protocol=vrrp --permanent
   sudo firewall-cmd --reload

   # Or use unicast instead
   ```

3. **Priority misconfiguration**
   ```bash
   # Check priority on each node
   grep priority /etc/keepalived/keepalived.conf

   # Ensure MASTER has highest priority
   ```

### Problem: VIP Flapping

**Symptoms:**
- VIP moving back and forth between nodes
- Connection interruptions

**Diagnosis:**

```bash
# Check keepalived logs for transitions
journalctl -u keepalived | grep -i "transition\|master\|backup"
```

**Solutions:**

1. **Increase preemption delay**
   ```
   # In keepalived.conf
   preempt_delay 60
   ```

2. **Disable preemption**
   ```
   # In keepalived.conf on BACKUP nodes
   nopreempt
   ```

3. **Network instability**
   ```bash
   # Check for packet loss
   ping -c 100 <other-haproxy-node>
   ```

---

## PgBouncer Problems

### Problem: PgBouncer Not Accepting Connections

**Symptoms:**
- Cannot connect to port 6432
- "connection refused" errors

**Diagnosis:**

```bash
# Check PgBouncer status
systemctl status pgbouncer

# Check logs
journalctl -u pgbouncer -n 100

# Check if listening
ss -tlnp | grep 6432

# Check config
pgbouncer -d /etc/pgbouncer/pgbouncer.ini --config-check
```

**Solutions:**

1. **Auth file missing/incorrect**
   ```bash
   # Check userlist.txt
   cat /etc/pgbouncer/userlist.txt

   # Format: "username" "password"
   # Passwords must match PostgreSQL
   ```

2. **Listen address misconfigured**
   ```ini
   # In pgbouncer.ini, change:
   listen_addr = *
   # or specific IP
   ```

### Problem: "no more connections allowed"

**Symptoms:**
- PgBouncer rejecting new connections
- `max_client_conn` reached

**Immediate Relief:**

```bash
# Check current connections
psql -h localhost -p 6432 -U postgres pgbouncer -c "SHOW CLIENTS;"
psql -h localhost -p 6432 -U postgres pgbouncer -c "SHOW POOLS;"

# Kill idle connections
psql -h localhost -p 6432 -U postgres pgbouncer -c "KILL <database>;"
```

**Long-term Solution:**

```yaml
# Increase limits
pgbouncer_max_client_conn: 2000
pgbouncer_default_pool_size: 50
```

---

## Backup Issues (pgBackRest)

### Problem: Backup Failing

**Symptoms:**
- `pgbackrest backup` command fails
- No recent backups in `pgbackrest info`

**Diagnosis:**

```bash
# Check backup status
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster info

# Run backup with verbose logging
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --log-level-console=detail backup

# Check pgBackRest logs
cat /var/log/pgbackrest/postgres_ha_cluster-backup.log
```

**Common Issues:**

1. **Stanza not created**
   ```bash
   # Create stanza
   sudo -u postgres pgbackrest --stanza=postgres_ha_cluster stanza-create

   # Verify
   sudo -u postgres pgbackrest --stanza=postgres_ha_cluster check
   ```

2. **Cannot connect to PostgreSQL**
   ```bash
   # Test connection
   sudo -u postgres psql -c "SELECT 1;"

   # Check archive_command
   sudo -u postgres psql -c "SHOW archive_command;"
   ```

3. **SSH connectivity issues** (if using SSH protocol)
   ```bash
   # Test SSH from backup server to PostgreSQL nodes
   sudo -u postgres ssh postgres@pg1 hostname
   sudo -u postgres ssh postgres@pg2 hostname
   sudo -u postgres ssh postgres@pg3 hostname

   # Test SSH from PostgreSQL nodes to backup server
   sudo -u postgres ssh postgres@backup1 hostname

   # Check SSH key exists
   ls -la ~postgres/.ssh/id_rsa
   ls -la ~postgres/.ssh/authorized_keys

   # Check known_hosts
   cat ~postgres/.ssh/known_hosts
   ```

4. **TLS certificate issues** (if using TLS protocol)
   ```bash
   # Check certificate paths
   grep -E "tls|cert|key" /etc/pgbackrest/pgbackrest.conf

   # Verify certificates exist
   ls -la /etc/pgbackrest/ssl/

   # Test TLS connection
   nc -zv <backup-server> 8432
   ```

### Problem: WAL Archiving Failing

**Symptoms:**
- `archive_command` returning errors
- WAL files accumulating in pg_wal
- Backup not current

**Diagnosis:**

```bash
# Check archive status
psql -c "SELECT * FROM pg_stat_archiver;"

# Check failed archives
ls -la /var/lib/postgresql/18/main/pg_wal/archive_status/*.ready

# Test archive command manually
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster archive-push \
  /var/lib/postgresql/18/main/pg_wal/<wal-file>
```

**Solutions:**

1. **Repository server unreachable**
   ```bash
   # For SSH protocol (default)
   sudo -u postgres ssh postgres@<backup-server> hostname

   # If SSH fails, check:
   # - SSH key exists: ls -la ~postgres/.ssh/id_rsa
   # - Known hosts: ssh-keyscan <backup-server> >> ~postgres/.ssh/known_hosts
   # - Firewall: nc -zv <backup-server> 22

   # For TLS protocol
   nc -zv <backup-server> 8432
   ```

2. **Disk full on repository**
   ```bash
   # On backup server
   df -h /var/lib/pgbackrest

   # Expire old backups
   sudo -u postgres pgbackrest --stanza=postgres_ha_cluster expire
   ```

### Problem: Cannot Restore from Backup

**Symptoms:**
- Restore command fails
- Cannot find backup or WAL files

**Resolution:**

```bash
# List available backups
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster info

# Restore with verbose output
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --log-level-console=detail \
  --delta restore

# If specific backup needed
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --set=<backup-label> restore
```

---

## TLS/Certificate Problems

### Problem: Certificate Expired

**Symptoms:**
- Services failing to start
- "certificate has expired" errors

**Diagnosis:**

```bash
# Check etcd certificates
openssl x509 -in /etc/etcd/ssl/<hostname>.crt -noout -dates

# Check Patroni certificates
openssl x509 -in /etc/patroni/ssl/<hostname>.crt -noout -dates

# Check pgBackRest certificates
openssl x509 -in /etc/pgbackrest/ssl/<hostname>.crt -noout -dates
```

**Resolution:**

```bash
# Regenerate certificates by re-running the roles
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags etcd
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags patroni
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags pgbackrest
```

### Problem: Certificate Verification Failed

**Symptoms:**
- "unable to verify the first certificate"
- "certificate signed by unknown authority"

**Diagnosis:**

```bash
# Verify certificate chain
openssl verify -CAfile /etc/etcd/ssl/ca.crt /etc/etcd/ssl/<hostname>.crt

# Check if CA is correct
openssl x509 -in /etc/etcd/ssl/ca.crt -noout -subject -issuer
```

**Solutions:**

1. **CA certificate missing or wrong**
   ```bash
   # Ensure CA is distributed to all nodes
   # Re-run the role to redistribute
   ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags etcd
   ```

2. **Certificate hostname mismatch**
   ```bash
   # Check certificate SANs
   openssl x509 -in /etc/etcd/ssl/<hostname>.crt -noout -text | grep -A1 "Subject Alternative Name"

   # Ensure hostname matches
   ```

---

## Performance Issues

### Problem: Slow Queries

**Diagnosis:**

```bash
# Find slow queries
psql -c "SELECT pid, now() - query_start AS duration, query
         FROM pg_stat_activity
         WHERE state = 'active' AND query_start < now() - interval '5 seconds'
         ORDER BY duration DESC;"

# Check for missing indexes
psql -c "SELECT schemaname, relname, seq_scan, seq_tup_read,
                idx_scan, idx_tup_fetch
         FROM pg_stat_user_tables
         WHERE seq_scan > 0
         ORDER BY seq_tup_read DESC
         LIMIT 20;"

# Enable query logging temporarily
psql -c "ALTER SYSTEM SET log_min_duration_statement = '1000';"
psql -c "SELECT pg_reload_conf();"
```

**Solutions:**

```bash
# Analyze tables
psql -c "ANALYZE;"

# Check for bloat
psql -c "SELECT schemaname, tablename,
                pg_size_pretty(pg_total_relation_size(schemaname||'.'||tablename)) as size
         FROM pg_tables
         WHERE schemaname = 'public'
         ORDER BY pg_total_relation_size(schemaname||'.'||tablename) DESC;"

# Vacuum if needed
psql -c "VACUUM ANALYZE;"
```

### Problem: High CPU Usage

**Diagnosis:**

```bash
# Check active queries
psql -c "SELECT pid, usename, query_start, state, query
         FROM pg_stat_activity
         WHERE state = 'active'
         ORDER BY query_start;"

# Check wait events
psql -c "SELECT wait_event_type, wait_event, count(*)
         FROM pg_stat_activity
         WHERE state = 'active'
         GROUP BY 1,2
         ORDER BY 3 DESC;"
```

### Problem: High Memory Usage

**Diagnosis:**

```bash
# Check PostgreSQL memory usage
psql -c "SHOW shared_buffers;"
psql -c "SHOW work_mem;"

# Check connection count (each uses memory)
psql -c "SELECT count(*) FROM pg_stat_activity;"

# Check for memory-heavy queries
psql -c "SELECT pid, usename,
                pg_size_pretty(pg_backend_memory_contexts.total_bytes) as memory
         FROM pg_stat_activity
         JOIN pg_backend_memory_contexts ON pid = pg_backend_pid();"
```

---

## Network Problems

### Problem: Connectivity Between Nodes

**Diagnosis:**

```bash
# Test basic connectivity
ping <other-node>

# Test specific ports
nc -zv <etcd-node> 2379
nc -zv <pg-node> 5432
nc -zv <pg-node> 8008
nc -zv <haproxy-node> 5432

# Check for packet loss
mtr --report <other-node>

# Check firewall rules
sudo firewall-cmd --list-all
sudo iptables -L -n
```

### Problem: DNS Resolution Issues

**Diagnosis:**

```bash
# Check DNS resolution
nslookup <hostname>
dig <hostname>

# Check /etc/hosts
cat /etc/hosts

# Check if using hostnames in config
grep -r "host" /etc/patroni/patroni.yml
```

**Solution:**

```bash
# Ensure /etc/hosts is populated (done by common role)
# Or use IP addresses instead of hostnames
```

---

## Recovery Procedures

### Procedure: Reinitialize a Failed Replica

```bash
# 1. Check current state
patronictl -c /etc/patroni/patroni.yml list

# 2. Reinitialize the failed replica
patronictl -c /etc/patroni/patroni.yml reinit postgres_ha_cluster <replica-name>

# 3. Monitor progress
watch patronictl -c /etc/patroni/patroni.yml list
```

### Procedure: Perform Planned Switchover

```bash
# 1. Check cluster is healthy
patronictl -c /etc/patroni/patroni.yml list

# 2. Check replication lag is minimal
psql -c "SELECT client_addr, pg_wal_lsn_diff(sent_lsn, replay_lsn) as lag
         FROM pg_stat_replication;"

# 3. Perform switchover
patronictl -c /etc/patroni/patroni.yml switchover postgres_ha_cluster \
  --candidate <new-leader> --force

# 4. Verify
patronictl -c /etc/patroni/patroni.yml list
```

### Procedure: Emergency Failover

```bash
# WARNING: May result in data loss if replica is behind

# 1. If Patroni automatic failover not working, force it
patronictl -c /etc/patroni/patroni.yml failover postgres_ha_cluster

# 2. Select the replica with least lag

# 3. Verify new leader
patronictl -c /etc/patroni/patroni.yml list
```

### Procedure: Restore from Backup

```bash
# 1. Stop Patroni on the node to restore
sudo systemctl stop patroni

# 2. Remove old data
sudo rm -rf /var/lib/postgresql/18/main/*

# 3. Restore from pgBackRest
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --delta restore

# 4. Start Patroni
sudo systemctl start patroni

# 5. Monitor recovery
patronictl -c /etc/patroni/patroni.yml list
```

### Procedure: Point-in-Time Recovery

```bash
# 1. Stop Patroni
sudo systemctl stop patroni

# 2. Remove old data
sudo rm -rf /var/lib/postgresql/18/main/*

# 3. Restore to specific time
sudo -u postgres pgbackrest --stanza=postgres_ha_cluster \
  --target="2024-01-15 14:30:00" \
  --target-action=promote \
  --type=time restore

# 4. Start Patroni
sudo systemctl start patroni
```

### Procedure: Complete Cluster Rebuild

```bash
# Use this when cluster is completely broken

# 1. Stop all Patroni instances
ansible postgres_cluster -m systemd -a "name=patroni state=stopped" -b

# 2. Clear etcd data (CAUTION!)
etcdctl del /service/postgres_ha_cluster --prefix

# 3. Identify node with most recent data
# Check pg_controldata on each node
sudo -u postgres pg_controldata /var/lib/postgresql/18/main | grep "Latest checkpoint"

# 4. Start Patroni on the most recent node first
sudo systemctl start patroni

# 5. Reinitialize other nodes
patronictl -c /etc/patroni/patroni.yml reinit postgres_ha_cluster pg2
patronictl -c /etc/patroni/patroni.yml reinit postgres_ha_cluster pg3
```

---

## Logging and Monitoring

### Enable Verbose Logging

```bash
# PostgreSQL - temporary verbose logging
psql -c "ALTER SYSTEM SET log_min_duration_statement = '0';"
psql -c "ALTER SYSTEM SET log_statement = 'all';"
psql -c "SELECT pg_reload_conf();"

# Remember to disable after troubleshooting!
psql -c "ALTER SYSTEM RESET log_min_duration_statement;"
psql -c "ALTER SYSTEM RESET log_statement;"
psql -c "SELECT pg_reload_conf();"
```

### Key Log Files

| Component | Log Location |
|-----------|-------------|
| Patroni | `journalctl -u patroni` |
| PostgreSQL | `/var/log/postgresql/postgresql-18-main.log` |
| etcd | `journalctl -u etcd` |
| HAProxy | `journalctl -u haproxy` or `/var/log/haproxy.log` |
| keepalived | `journalctl -u keepalived` |
| PgBouncer | `journalctl -u pgbouncer` |
| pgBackRest | `/var/log/pgbackrest/*.log` |

### Useful Monitoring Queries

```sql
-- Cluster state
SELECT * FROM pg_stat_replication;
SELECT * FROM pg_stat_wal_receiver;  -- On replica
SELECT * FROM pg_replication_slots;

-- Activity
SELECT * FROM pg_stat_activity;
SELECT * FROM pg_locks WHERE NOT granted;

-- Performance
SELECT * FROM pg_stat_bgwriter;
SELECT * FROM pg_stat_database;
SELECT * FROM pg_stat_user_tables;
SELECT * FROM pg_stat_user_indexes;
```

---

## Getting Help

If issues persist after following this guide:

1. **Gather diagnostic information:**
   ```bash
   # Create diagnostic bundle
   mkdir -p /tmp/pg-diag
   patronictl -c /etc/patroni/patroni.yml list > /tmp/pg-diag/patroni-list.txt
   journalctl -u patroni --since "1 hour ago" > /tmp/pg-diag/patroni.log
   journalctl -u etcd --since "1 hour ago" > /tmp/pg-diag/etcd.log
   cat /etc/patroni/patroni.yml > /tmp/pg-diag/patroni-config.yml
   pg_isready -h localhost -p 5432 > /tmp/pg-diag/pg-ready.txt 2>&1
   tar -czvf /tmp/pg-diagnostics.tar.gz /tmp/pg-diag/
   ```

2. **Consult documentation:**
   - [Patroni Documentation](https://patroni.readthedocs.io/)
   - [Percona PostgreSQL Documentation](https://docs.percona.com/postgresql/)
   - [pgBackRest Documentation](https://pgbackrest.org/)
   - [etcd Documentation](https://etcd.io/docs/)

3. **Community support:**
   - [Percona Community Forum](https://forums.percona.com/)
   - [PostgreSQL Mailing Lists](https://www.postgresql.org/list/)
