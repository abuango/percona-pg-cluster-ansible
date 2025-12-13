#!/bin/bash
# Validate that all required environment variables are set
# Usage: ./scripts/validate-env.sh

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "=========================================="
echo "Validating Environment Variables"
echo "=========================================="

ERRORS=0
WARNINGS=0

check_required() {
    local var_name=$1
    local description=$2
    if [ -z "${!var_name}" ]; then
        echo -e "${RED}ERROR${NC}: $var_name is not set ($description)"
        ((ERRORS++))
    else
        echo -e "${GREEN}OK${NC}: $var_name is set"
    fi
}

check_optional() {
    local var_name=$1
    local description=$2
    if [ -z "${!var_name}" ]; then
        echo -e "${YELLOW}WARN${NC}: $var_name is not set ($description)"
        ((WARNINGS++))
    else
        echo -e "${GREEN}OK${NC}: $var_name is set"
    fi
}

check_length() {
    local var_name=$1
    local max_length=$2
    local value="${!var_name}"
    if [ -n "$value" ] && [ ${#value} -gt $max_length ]; then
        echo -e "${RED}ERROR${NC}: $var_name exceeds $max_length characters (current: ${#value})"
        ((ERRORS++))
    fi
}

echo ""
echo "--- Required Credentials ---"
check_required "PG_SUPERUSER_PASSWORD" "PostgreSQL superuser password"
check_required "PG_REPLICATION_PASSWORD" "PostgreSQL replication password"
check_required "PATRONI_API_PASSWORD" "Patroni REST API password"
check_required "HAPROXY_STATS_PASSWORD" "HAProxy stats dashboard password"
check_required "KEEPALIVED_AUTH_PASS" "Keepalived VRRP auth (max 8 chars)"
check_required "ETCD_ROOT_PASSWORD" "etcd root password"

# Check keepalived password length
check_length "KEEPALIVED_AUTH_PASS" 8

echo ""
echo "--- AWS S3 Backup (Optional) ---"
if [ -n "$AWS_S3_BUCKET" ]; then
    check_optional "AWS_S3_REGION" "AWS region"
    check_optional "AWS_ACCESS_KEY_ID" "AWS access key (or use IAM role)"
    check_optional "AWS_SECRET_ACCESS_KEY" "AWS secret key (or use IAM role)"
else
    echo -e "${YELLOW}SKIP${NC}: AWS S3 not configured"
fi

echo ""
echo "--- Google Cloud Storage Backup (Optional) ---"
if [ -n "$GCS_BUCKET" ]; then
    check_optional "GCS_KEY_FILE" "GCS service account key file"
else
    echo -e "${YELLOW}SKIP${NC}: GCS not configured"
fi

echo ""
echo "--- Azure Blob Storage Backup (Optional) ---"
if [ -n "$AZURE_STORAGE_CONTAINER" ]; then
    check_optional "AZURE_STORAGE_ACCOUNT" "Azure storage account"
    check_optional "AZURE_STORAGE_KEY" "Azure storage key"
else
    echo -e "${YELLOW}SKIP${NC}: Azure not configured"
fi

echo ""
echo "=========================================="
if [ $ERRORS -gt 0 ]; then
    echo -e "${RED}FAILED${NC}: $ERRORS errors, $WARNINGS warnings"
    echo ""
    echo "To fix:"
    echo "  1. Copy .env.example to .env"
    echo "  2. Fill in the required values"
    echo "  3. Run: set -a; source .env; set +a"
    echo ""
    exit 1
else
    echo -e "${GREEN}PASSED${NC}: All required variables set ($WARNINGS warnings)"
    exit 0
fi
