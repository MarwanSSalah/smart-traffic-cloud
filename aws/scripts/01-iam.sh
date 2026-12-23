#!/usr/bin/env bash
# STEP 1 - Least-privilege IAM (run in AWS CloudShell as your IAM admin user, NOT root)
#   bash aws/scripts/01-iam.sh
# Creates: password policy, 5 role-based groups + users, ECS/Lambda roles,
#          GitHub OIDC provider + deploy role (no access keys anywhere).
set -euo pipefail
cd "$(dirname "$0")/../.."
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
P=iam/policies

if grep -q "__ACCOUNT_ID__" $P/*.json; then echo "Run tools/configure.sh first"; exit 1; fi

echo "== Password policy"
aws iam update-account-password-policy --minimum-password-length 15 --require-symbols \
  --require-numbers --require-uppercase-characters --require-lowercase-characters \
  --allow-users-to-change-password --max-password-age 90 --password-reuse-prevention 5

create_policy() {  # name
  local arn="arn:aws:iam::${ACCOUNT_ID}:policy/$1"
  if aws iam get-policy --policy-arn "$arn" >/dev/null 2>&1; then
    # update: new default version, delete oldest non-default if 5 exist
    local old=$(aws iam list-policy-versions --policy-arn "$arn" --query 'Versions[?IsDefaultVersion==`false`].VersionId' --output text)
    for v in $old; do aws iam delete-policy-version --policy-arn "$arn" --version-id "$v"; done
    aws iam create-policy-version --policy-arn "$arn" --policy-document "file://$P/$1.json" --set-as-default >/dev/null
    echo "  updated policy $1"
  else
    aws iam create-policy --policy-name "$1" --policy-document "file://$P/$1.json" >/dev/null
    echo "  created policy $1"
  fi
}

echo "== Customer-managed policies"
for p in TC-BaseSelfService TC-FrontendPolicy TC-BackendPolicy TC-DBAPolicy TC-EvidencePolicy \
         TC-OperatorPolicy TC-GitHubActionsDeployPolicy TC-EcsExecutionSecretsPolicy \
         TC-ApiTaskPolicy TC-WorkerTaskPolicy TC-LambdaAlertPolicy; do
  create_policy $p
done

echo "== Groups and users (one user per team role)"
declare -A GROUP_POLICY=(
  [TC-Frontend]=TC-FrontendPolicy
  [TC-Backend]=TC-BackendPolicy
  [TC-DBA]=TC-DBAPolicy
  [TC-Evidence]=TC-EvidencePolicy
  [TC-Operator]=TC-OperatorPolicy
)
declare -A GROUP_USER=(
  [TC-Frontend]=frontend-dev1
  [TC-Backend]=backend-dev1
  [TC-DBA]=dba1
  [TC-Evidence]=evidence-admin1
  [TC-Operator]=traffic-operator1
)
CRED_FILE=~/tc-user-passwords.txt
: > $CRED_FILE; chmod 600 $CRED_FILE
for g in "${!GROUP_POLICY[@]}"; do
  aws iam create-group --group-name "$g" >/dev/null 2>&1 || true
  aws iam attach-group-policy --group-name "$g" --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/${GROUP_POLICY[$g]}"
  aws iam attach-group-policy --group-name "$g" --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/TC-BaseSelfService"
  u=${GROUP_USER[$g]}
  if ! aws iam get-user --user-name "$u" >/dev/null 2>&1; then
    aws iam create-user --user-name "$u" --tags Key=Project,Value=SmartTraffic Key=TeamRole,Value="$g" >/dev/null
    pw="Tc!$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 16)9a"
    aws iam create-login-profile --user-name "$u" --password "$pw" --password-reset-required >/dev/null
    echo "$u  $pw" >> $CRED_FILE
  fi
  aws iam add-user-to-group --group-name "$g" --user-name "$u"
  echo "  $g  <- $u  (${GROUP_POLICY[$g]})"
done
echo "  Temporary passwords saved to $CRED_FILE (users must change at first sign-in)"
echo "  Sign-in URL: https://${ACCOUNT_ID}.signin.aws.amazon.com/console"

role() {  # name trustfile policy...
  local name=$1 trust=$2; shift 2
  aws iam create-role --role-name "$name" --assume-role-policy-document "file://$trust" >/dev/null 2>&1 \
    || aws iam update-assume-role-policy --role-name "$name" --policy-document "file://$trust"
  for pol in "$@"; do aws iam attach-role-policy --role-name "$name" --policy-arn "$pol"; done
  echo "  role $name"
}
echo "== Service roles"
CP="arn:aws:iam::${ACCOUNT_ID}:policy"
role tc-ecs-execution-role $P/trust-ecs-tasks.json \
  arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy $CP/TC-EcsExecutionSecretsPolicy
role tc-api-task-role    $P/trust-ecs-tasks.json $CP/TC-ApiTaskPolicy
role tc-worker-task-role $P/trust-ecs-tasks.json $CP/TC-WorkerTaskPolicy
role tc-lambda-alert-role $P/trust-lambda.json  $CP/TC-LambdaAlertPolicy

echo "== GitHub Actions OIDC (no stored AWS keys in GitHub)"
aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com >/dev/null 2>&1 || echo "  OIDC provider already exists"
if grep -q "__GITHUB_REPO__" $P/trust-github-oidc.json; then
  echo "  !! GITHUB_REPO not set - run: GITHUB_REPO=owner/repo bash tools/configure.sh, then re-run this script"
else
  role tc-github-actions-role $P/trust-github-oidc.json $CP/TC-GitHubActionsDeployPolicy
  echo "  Put this in GitHub secret AWS_ROLE_ARN: arn:aws:iam::${ACCOUNT_ID}:role/tc-github-actions-role"
fi
echo "Done."
