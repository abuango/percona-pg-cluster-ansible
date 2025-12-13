# Secrets Management Guide

This guide explains how to manage credentials and sensitive configuration for the PostgreSQL HA cluster.

## Overview

All credentials are managed via environment variables, keeping them separate from version-controlled configuration files. This approach supports:

- **Local development** via `.env` files
- **GitLab CI/CD** via CI/CD Variables
- **Other CI systems** via environment variables
- **Ansible Vault** for additional encryption layer (optional)

## Quick Start

### Local Development

```bash
# 1. Copy the example file
cp .env.example .env

# 2. Edit with your credentials
vim .env

# 3. Load the environment
set -a; source .env; set +a

# 4. Validate (optional but recommended)
./scripts/validate-env.sh

# 5. Run Ansible
ansible-playbook -i inventory/hosts.yml playbooks/site.yml
```

### GitLab CI/CD

1. Go to **Settings > CI/CD > Variables**
2. Add each required variable
3. Mark sensitive values as **Masked** and **Protected**
4. Push to trigger the pipeline

## Required Environment Variables

| Variable | Description | Example |
|----------|-------------|---------|
| `PG_SUPERUSER_PASSWORD` | PostgreSQL superuser password | `MySecureP@ss2024!` |
| `PG_REPLICATION_PASSWORD` | Replication user password | `ReplicaP@ss2024!` |
| `PATRONI_API_PASSWORD` | Patroni REST API password | `PatroniP@ss2024!` |
| `HAPROXY_STATS_PASSWORD` | HAProxy dashboard password | `HaproxyP@ss2024!` |
| `KEEPALIVED_AUTH_PASS` | VRRP authentication (max 8 chars!) | `KApass24` |
| `ETCD_ROOT_PASSWORD` | etcd root user password | `EtcdP@ss2024!` |

### Password Requirements

- **Minimum length:** 12 characters (recommended 16+)
- **Complexity:** Mix of uppercase, lowercase, numbers, symbols
- **Special case:** `KEEPALIVED_AUTH_PASS` must be 8 characters or less (VRRP protocol limitation)

## Optional Environment Variables

### Network Configuration

| Variable | Description | Default |
|----------|-------------|---------|
| `VIRTUAL_IP` | Keepalived VIP address | From `group_vars/all.yml` |
| `VIRTUAL_IP_INTERFACE` | Network interface for VIP | `eth0` |
| `EXTERNAL_LB_ADDRESS` | External LB address | From `group_vars/all.yml` |

### AWS S3 Backup

| Variable | Description |
|----------|-------------|
| `AWS_S3_BUCKET` | S3 bucket name |
| `AWS_S3_REGION` | AWS region (default: us-east-1) |
| `AWS_ACCESS_KEY_ID` | AWS access key (or use IAM role) |
| `AWS_SECRET_ACCESS_KEY` | AWS secret key (or use IAM role) |
| `AWS_S3_ENDPOINT` | Custom endpoint for S3-compatible storage |

### Google Cloud Storage Backup

| Variable | Description |
|----------|-------------|
| `GCS_BUCKET` | GCS bucket name |
| `GCS_KEY_FILE` | Path to service account JSON key |

### Azure Blob Storage Backup

| Variable | Description |
|----------|-------------|
| `AZURE_STORAGE_CONTAINER` | Azure container name |
| `AZURE_STORAGE_ACCOUNT` | Azure storage account name |
| `AZURE_STORAGE_KEY` | Azure storage access key |

## GitLab CI/CD Setup

### Step 1: Add Variables

Navigate to **Settings > CI/CD > Variables** and add:

| Key | Value | Options |
|-----|-------|---------|
| `PG_SUPERUSER_PASSWORD` | `<password>` | Masked, Protected |
| `PG_REPLICATION_PASSWORD` | `<password>` | Masked, Protected |
| `PATRONI_API_PASSWORD` | `<password>` | Masked, Protected |
| `HAPROXY_STATS_PASSWORD` | `<password>` | Masked, Protected |
| `KEEPALIVED_AUTH_PASS` | `<password>` | Masked, Protected |
| `ETCD_ROOT_PASSWORD` | `<password>` | Masked, Protected |
| `SSH_PRIVATE_KEY` | `<base64>` | Masked, Protected, File |

### Step 2: Prepare SSH Key

```bash
# Generate base64-encoded SSH key
cat ~/.ssh/id_rsa | base64 -w 0 > ssh_key_base64.txt

# Add content to SSH_PRIVATE_KEY variable
# Then delete the file!
rm ssh_key_base64.txt
```

### Step 3: Optional - Known Hosts

```bash
# Scan your hosts
ssh-keyscan -H 10.0.1.1 10.0.1.2 10.0.1.3 > known_hosts

# Base64 encode
cat known_hosts | base64 -w 0 > known_hosts_base64.txt

# Add to SSH_KNOWN_HOSTS variable
```

### Step 4: Cloud Backup Credentials (Optional)

For AWS S3:
```
AWS_S3_BUCKET=my-postgres-backups
AWS_S3_REGION=us-east-1
AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE
AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
```

For GCS (base64-encode the service account JSON):
```bash
cat service-account.json | base64 -w 0
# Add result to GCS_KEY_FILE_CONTENT
```

## Variable Protection Levels

### GitLab Options

| Option | Description | Recommended For |
|--------|-------------|-----------------|
| **Masked** | Hidden in job logs | All passwords |
| **Protected** | Only available in protected branches | Production credentials |
| **Environment scope** | Limit to specific environments | Staging vs production |

### Recommended Configuration

```
Production credentials:
  - Masked: Yes
  - Protected: Yes
  - Environment: production

Staging credentials:
  - Masked: Yes
  - Protected: No (or staging-only)
  - Environment: staging
```

## Using Ansible Vault (Alternative)

For additional security, you can encrypt credentials with Ansible Vault:

### Create Encrypted File

```bash
# Create vault-encrypted credentials
ansible-vault create group_vars/vault.yml
```

Contents:
```yaml
vault_pg_superuser_password: "MySecurePassword"
vault_pg_replication_password: "ReplicationPassword"
vault_patroni_api_password: "PatroniPassword"
vault_haproxy_stats_password: "HaproxyPassword"
vault_keepalived_auth_pass: "Keepaliv"
vault_etcd_root_password: "EtcdPassword"
```

### Reference in credentials.yml

```yaml
postgresql_superuser_password: "{{ vault_pg_superuser_password }}"
postgresql_replication_password: "{{ vault_pg_replication_password }}"
# ... etc
```

### Run with Vault

```bash
# Interactive password prompt
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --ask-vault-pass

# Or with password file
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --vault-password-file ~/.vault_pass
```

### GitLab CI with Vault

```yaml
# In .gitlab-ci.yml
deploy:production:
  script:
    - echo "$VAULT_PASSWORD" > .vault_pass
    - ansible-playbook -i inventory/hosts.yml playbooks/site.yml --vault-password-file .vault_pass
    - rm .vault_pass
```

## Security Best Practices

### Do's

1. **Use strong, unique passwords** for each service
2. **Rotate credentials** regularly (at least every 90 days)
3. **Use IAM roles** instead of access keys when possible (AWS)
4. **Limit variable scope** to specific environments/branches
5. **Audit access** to CI/CD variables regularly
6. **Use Masked variables** to prevent log exposure

### Don'ts

1. **Never commit `.env` files** to version control
2. **Never hardcode credentials** in playbooks or templates
3. **Never share credentials** via chat, email, or tickets
4. **Never use the same password** for staging and production
5. **Never expose credentials** in CI/CD logs

## Credential Rotation

### PostgreSQL Passwords

```bash
# 1. Update environment variable
export PG_SUPERUSER_PASSWORD="NewSecurePassword"

# 2. Run update playbook (creates pg_hba reload)
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags patroni

# 3. Update application connection strings
```

### Certificate Renewal

Certificates are auto-generated and valid for 1 year. To renew:

```bash
# Re-run the role to regenerate certificates
ansible-playbook -i inventory/hosts.yml playbooks/site.yml --tags etcd,patroni,pgbackrest
```

## Troubleshooting

### "Variable not set" Errors

```bash
# Check if variable is loaded
echo $PG_SUPERUSER_PASSWORD

# Reload environment
set -a; source .env; set +a

# Validate all variables
./scripts/validate-env.sh
```

### GitLab Pipeline Failing

1. Check **Settings > CI/CD > Variables** for typos
2. Ensure variables are not scoped to wrong environment
3. Check if variable is protected but branch is not
4. Verify base64 encoding for SSH keys

### "Authentication failed" in Ansible

```bash
# Test with verbose output
ansible-playbook -i inventory/hosts.yml playbooks/site.yml -vvv

# Check if credential is being loaded
ansible -i inventory/hosts.yml all -m debug -a "var=postgresql_superuser_password"
```

## File Reference

| File | Purpose | Commit to Git? |
|------|---------|----------------|
| `.env.example` | Template for environment variables | Yes |
| `.env` | Actual credentials (local only) | **NO** |
| `group_vars/credentials.yml` | Maps env vars to Ansible vars | Yes |
| `group_vars/all.yml` | Non-sensitive configuration | Yes |
| `.gitlab-ci.yml` | CI/CD pipeline definition | Yes |
| `scripts/validate-env.sh` | Validates required variables | Yes |
