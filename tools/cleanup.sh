#!/usr/bin/env bash
# STEP 5 - Clean up EVERYTHING (stops all charges). Run in CloudShell.
#   bash tools/cleanup.sh            # deletes all project resources, keeps IAM users/groups
#   bash tools/cleanup.sh --iam      # also deletes IAM users, groups, roles, policies
# Take your "after" screenshots when it finishes (empty ECS, EC2, RDS, VPC, S3 lists).
set -uo pipefail
REGION=${REGION:-us-east-1}; export AWS_DEFAULT_REGION=$REGION
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
[ -f ~/tc-ids.env ] && source ~/tc-ids.env
say() { echo -e "\n== $*"; }

read -rp "This deletes ALL Smart Traffic resources in $ACCOUNT_ID/$REGION. Type DELETE: " ok
[ "$ok" = "DELETE" ] || exit 1

say "Auto scaling + ECS services"
aws application-autoscaling deregister-scalable-target --service-namespace ecs --resource-id service/tc-cluster/tc-api-svc --scalable-dimension ecs:service:DesiredCount 2>/dev/null
for s in tc-client-svc tc-api-svc tc-worker-svc; do
  aws ecs update-service --cluster tc-cluster --service $s --desired-count 0 >/dev/null 2>&1
  aws ecs delete-service --cluster tc-cluster --service $s --force >/dev/null 2>&1 && echo "  deleted $s"
done
aws ecs wait services-inactive --cluster tc-cluster --services tc-client-svc tc-api-svc tc-worker-svc 2>/dev/null
for fam in tc-client tc-api tc-worker; do
  for td in $(aws ecs list-task-definitions --family-prefix $fam --query taskDefinitionArns --output text); do
    aws ecs deregister-task-definition --task-definition $td >/dev/null
  done
done
aws ecs delete-cluster --cluster tc-cluster >/dev/null 2>&1 && echo "  deleted tc-cluster"

say "Private service names (Cloud Map tc.local)"
for id in $(aws servicediscovery list-services --filters Name=NAMESPACE_ID,Values=${NS:-none} --query 'Services[].Id' --output text 2>/dev/null); do
  for i in 1 2 3 4 5 6; do aws servicediscovery delete-service --id $id 2>/dev/null && echo "  deleted $id" && break; sleep 10; done
done
[ -n "${NS:-}" ] && aws servicediscovery delete-namespace --id $NS >/dev/null 2>&1 && sleep 45 && echo "  deleted namespace $NS"

say "Load balancer + target groups"
ALB=$(aws elbv2 describe-load-balancers --names tc-alb --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null)
if [ -n "$ALB" ] && [ "$ALB" != "None" ]; then
  aws elbv2 delete-load-balancer --load-balancer-arn $ALB && aws elbv2 wait load-balancers-deleted --load-balancer-arns $ALB && echo "  deleted tc-alb"
fi
sleep 10
for tg in tc-client-tg tc-api-tg; do
  arn=$(aws elbv2 describe-target-groups --names $tg --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null)
  [ -n "$arn" ] && aws elbv2 delete-target-group --target-group-arn $arn 2>/dev/null && echo "  deleted $tg"
done

say "RDS (no final snapshot) - takes ~5 min"
aws rds delete-db-instance --db-instance-identifier tc-db --skip-final-snapshot --delete-automated-backups >/dev/null 2>&1 \
  && aws rds wait db-instance-deleted --db-instance-identifier tc-db && echo "  deleted tc-db"
aws rds delete-db-subnet-group --db-subnet-group-name tc-db-subnets 2>/dev/null && echo "  deleted tc-db-subnets"

say "Jump server + key pair"
if [ -n "${JUMP:-}" ]; then
  aws ec2 terminate-instances --instance-ids $JUMP >/dev/null && aws ec2 wait instance-terminated --instance-ids $JUMP && echo "  terminated $JUMP"
fi
aws ec2 delete-key-pair --key-name tc-key 2>/dev/null

say "NAT gateway + Elastic IP"
if [ -n "${NAT:-}" ]; then
  aws ec2 delete-nat-gateway --nat-gateway-id $NAT >/dev/null 2>&1 && aws ec2 wait nat-gateway-deleted --nat-gateway-ids $NAT && echo "  deleted $NAT"
fi
[ -n "${EIP:-}" ] && aws ec2 release-address --allocation-id $EIP 2>/dev/null && echo "  released $EIP"

say "VPC (security groups, subnets, route tables, IGW)"
if [ -n "${VPC:-}" ]; then
  for sg in $(aws ec2 describe-security-groups --filters Name=vpc-id,Values=$VPC --query "SecurityGroups[?GroupName!='default'].GroupId" --output text); do
    aws ec2 revoke-security-group-ingress --group-id $sg --ip-permissions "$(aws ec2 describe-security-groups --group-ids $sg --query 'SecurityGroups[0].IpPermissions')" >/dev/null 2>&1
  done
  for sg in $(aws ec2 describe-security-groups --filters Name=vpc-id,Values=$VPC --query "SecurityGroups[?GroupName!='default'].GroupId" --output text); do
    aws ec2 delete-security-group --group-id $sg 2>/dev/null && echo "  deleted $sg"
  done
  for s in $(aws ec2 describe-subnets --filters Name=vpc-id,Values=$VPC --query 'Subnets[].SubnetId' --output text); do
    aws ec2 delete-subnet --subnet-id $s && echo "  deleted $s"
  done
  for rt in $(aws ec2 describe-route-tables --filters Name=vpc-id,Values=$VPC --query 'RouteTables[?Associations[0].Main!=`true`].RouteTableId' --output text); do
    aws ec2 delete-route-table --route-table-id $rt 2>/dev/null && echo "  deleted $rt"
  done
  if [ -n "${IGW:-}" ]; then
    aws ec2 detach-internet-gateway --internet-gateway-id $IGW --vpc-id $VPC 2>/dev/null
    aws ec2 delete-internet-gateway --internet-gateway-id $IGW 2>/dev/null && echo "  deleted $IGW"
  fi
  aws ec2 delete-vpc --vpc-id $VPC && echo "  deleted $VPC"
fi
[ -n "${PL_CF:-}" ] && aws ec2 delete-managed-prefix-list --prefix-list-id $PL_CF >/dev/null 2>&1 && echo "  deleted prefix list"

say "S3 buckets (all object versions)"
for b in tc-evidence-$ACCOUNT_ID tc-assets-$ACCOUNT_ID; do
  python3 - "$b" <<'EOF'
import sys, boto3
b = boto3.resource("s3").Bucket(sys.argv[1])
try:
    b.object_versions.delete(); b.objects.all().delete(); b.delete(); print("  deleted", sys.argv[1])
except Exception as e:
    print("  skip", sys.argv[1], type(e).__name__)
EOF
done

say "ECR, Lambda, SQS, SNS, secrets, logs, dashboard, alarms"
for r in tc-server tc-client; do aws ecr delete-repository --repository-name $r --force >/dev/null 2>&1 && echo "  deleted ECR $r"; done
aws lambda delete-function --function-name tc-evidence-alert 2>/dev/null && echo "  deleted Lambda"
for q in tc-violations tc-violations-dlq; do
  aws sqs delete-queue --queue-url https://sqs.$REGION.amazonaws.com/$ACCOUNT_ID/$q 2>/dev/null && echo "  deleted SQS $q"
done
for t in tc-citations tc-ops-alerts; do
  aws sns delete-topic --topic-arn arn:aws:sns:$REGION:$ACCOUNT_ID:$t 2>/dev/null && echo "  deleted SNS $t"
done
aws secretsmanager delete-secret --secret-id tc/pq-keys --force-delete-without-recovery >/dev/null 2>&1 && echo "  deleted tc/pq-keys"
for g in /ecs/tc-client /ecs/tc-api /ecs/tc-worker /aws/lambda/tc-evidence-alert /aws/rds/instance/tc-db/error /aws/ecs/containerinsights/tc-cluster/performance; do
  aws logs delete-log-group --log-group-name $g 2>/dev/null && echo "  deleted log group $g"
done
aws cloudwatch delete-dashboards --dashboard-names SmartTraffic-Operations 2>/dev/null && echo "  deleted dashboard"
aws cloudwatch delete-alarms --alarm-names tc-api-5xx tc-queue-backlog tc-dlq-not-empty tc-unhealthy-targets 2>/dev/null && echo "  deleted alarms"

if [ "${1:-}" = "--iam" ]; then
  say "IAM"
  for u in frontend-dev1 backend-dev1 dba1 evidence-admin1 traffic-operator1; do
    for g in $(aws iam list-groups-for-user --user-name $u --query 'Groups[].GroupName' --output text 2>/dev/null); do aws iam remove-user-from-group --user-name $u --group-name $g; done
    aws iam delete-login-profile --user-name $u 2>/dev/null; aws iam delete-user --user-name $u 2>/dev/null && echo "  deleted user $u"
  done
  for g in TC-Frontend TC-Backend TC-DBA TC-Evidence TC-Operator; do
    for p in $(aws iam list-attached-group-policies --group-name $g --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null); do aws iam detach-group-policy --group-name $g --policy-arn $p; done
    aws iam delete-group --group-name $g 2>/dev/null && echo "  deleted group $g"
  done
  for r in tc-ecs-execution-role tc-api-task-role tc-worker-task-role tc-lambda-alert-role tc-github-actions-role; do
    for p in $(aws iam list-attached-role-policies --role-name $r --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null); do aws iam detach-role-policy --role-name $r --policy-arn $p; done
    aws iam delete-role --role-name $r 2>/dev/null && echo "  deleted role $r"
  done
  for p in $(aws iam list-policies --scope Local --query "Policies[?starts_with(PolicyName,'TC-')].Arn" --output text); do
    for v in $(aws iam list-policy-versions --policy-arn $p --query 'Versions[?!IsDefaultVersion].VersionId' --output text); do aws iam delete-policy-version --policy-arn $p --version-id $v; done
    aws iam delete-policy --policy-arn $p && echo "  deleted policy ${p##*/}"
  done
fi

say "Leftover check (all should be empty)"
echo "ECS clusters : $(aws ecs list-clusters --query 'clusterArns' --output text | grep -c tc-cluster)"
echo "Running EC2  : $(aws ec2 describe-instances --filters Name=tag:Project,Values=SmartTraffic Name=instance-state-name,Values=running,pending --query 'length(Reservations)')"
echo "RDS          : $(aws rds describe-db-instances --query "length(DBInstances[?DBInstanceIdentifier=='tc-db'])")"
echo "NAT gateways : $(aws ec2 describe-nat-gateways --filter Name=state,Values=available,pending --query 'length(NatGateways)')"
echo "Load bal.    : $(aws elbv2 describe-load-balancers --query "length(LoadBalancers[?LoadBalancerName=='tc-alb'])")"
echo "Elastic IPs  : $(aws ec2 describe-addresses --query 'length(Addresses)')"
echo "Done. Check Billing > Bills tomorrow to confirm no new charges."
