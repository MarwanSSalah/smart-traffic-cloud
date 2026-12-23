#!/usr/bin/env bash
# Fills the placeholders (ACCOUNT_ID, REGION, GITHUB_REPO, DB_ENDPOINT, ...) in the
# IAM policies, ECS task definitions and dashboard.
# Safe to run more than once: run it now, and again after RDS / the ALB exist.
#
#   bash tools/configure.sh
set -euo pipefail
cd "$(dirname "$0")/.."

REGION="${REGION:-us-east-1}"
ACCOUNT_ID="${ACCOUNT_ID:-$(aws sts get-caller-identity --query Account --output text 2>/dev/null || true)}"
[ -z "$ACCOUNT_ID" ] && read -rp "AWS account ID (12 digits): " ACCOUNT_ID
[ -z "${GITHUB_REPO:-}" ] && read -rp "GitHub repo (owner/name), Enter to skip: " GITHUB_REPO || true

# Values that exist only later (leave empty on the first run)
DB_ENDPOINT="${DB_ENDPOINT:-$(aws rds describe-db-instances --db-instance-identifier tc-db --region "$REGION" --query 'DBInstances[0].Endpoint.Address' --output text 2>/dev/null || true)}"
RDS_SECRET_ARN="${RDS_SECRET_ARN:-$(aws rds describe-db-instances --db-instance-identifier tc-db --region "$REGION" --query 'DBInstances[0].MasterUserSecret.SecretArn' --output text 2>/dev/null || true)}"
PQ_SECRET_ARN="${PQ_SECRET_ARN:-$(aws secretsmanager describe-secret --secret-id tc/pq-keys --region "$REGION" --query ARN --output text 2>/dev/null || true)}"
ALB_DIM="${ALB_DIM:-$(aws elbv2 describe-load-balancers --names tc-alb --region "$REGION" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null | sed 's#.*:loadbalancer/##' || true)}"

FILES=$(ls iam/policies/*.json aws/ecs/*.json aws/cloudwatch/*.json)

replace() {  # replace <PLACEHOLDER> <value>
  local key="$1" val="$2"
  if [ -n "$val" ] && [ "$val" != "None" ]; then
    sed -i "s#__${key}__#${val}#g" $FILES
    echo "  ${key} -> ${val}"
  else
    echo "  ${key} (not available yet, kept)"
  fi
}
echo "Filling placeholders:"
replace ACCOUNT_ID "$ACCOUNT_ID"
replace REGION "$REGION"
replace GITHUB_REPO "${GITHUB_REPO:-}"
replace RDS_SECRET_ARN "$RDS_SECRET_ARN"
replace PQ_SECRET_ARN "$PQ_SECRET_ARN"
replace DB_ENDPOINT "$DB_ENDPOINT"
replace ALB_DIM "$ALB_DIM"

left=$(grep -lE "__[A-Z_]+__" $FILES || true)
[ -n "$left" ] && echo -e "\nStill has placeholders (run again later):\n$left" || echo -e "\nAll placeholders filled."
