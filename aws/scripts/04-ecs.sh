#!/usr/bin/env bash
# STEP 2c - ECS Fargate cluster, ALB with path routing, 3 services
#   bash tools/configure.sh        # fills DB endpoint + secret ARNs into the task definitions
#   CERT_ARN=<acm cert arn, optional> bash aws/scripts/04-ecs.sh
#
#   ALB  /api/*  -> tc-api-tg    -> tc-api-svc    (2 tasks, private subnets)
#        /*      -> tc-client-tg -> tc-client-svc (2 tasks)
#   tc-worker-svc (2 tasks) consumes SQS, no load balancer
set -euo pipefail
cd "$(dirname "$0")/../.."
REGION=${REGION:-us-east-1}; export AWS_DEFAULT_REGION=$REGION
source ~/tc-ids.env
if grep -q "__[A-Z_]*__" aws/ecs/*.json; then echo "Placeholders left in aws/ecs/*.json - run tools/configure.sh after RDS + 03-services.sh"; exit 1; fi

echo "== Cluster (Container Insights on)"
aws ecs create-cluster --cluster-name tc-cluster --settings name=containerInsights,value=enabled \
  --capacity-providers FARGATE FARGATE_SPOT >/dev/null

echo "== Task definitions"
for t in client api worker; do
  aws ecs register-task-definition --cli-input-json file://aws/ecs/taskdef-$t.json --query 'taskDefinition.taskDefinitionArn' --output text
done

echo "== Target groups"
TG_CLIENT=$(aws elbv2 create-target-group --name tc-client-tg --protocol HTTP --port 80 --vpc-id $VPC --target-type ip \
  --health-check-path /health --health-check-interval-seconds 15 --healthy-threshold-count 2 --unhealthy-threshold-count 2 \
  --query 'TargetGroups[0].TargetGroupArn' --output text)
TG_API=$(aws elbv2 create-target-group --name tc-api-tg --protocol HTTP --port 8000 --vpc-id $VPC --target-type ip \
  --health-check-path /api/health --health-check-interval-seconds 15 --healthy-threshold-count 2 --unhealthy-threshold-count 2 \
  --query 'TargetGroups[0].TargetGroupArn' --output text)
for tg in $TG_CLIENT $TG_API; do
  aws elbv2 modify-target-group-attributes --target-group-arn $tg --attributes Key=deregistration_delay.timeout_seconds,Value=30 >/dev/null
done
echo "TG_CLIENT=$TG_CLIENT" >> ~/tc-ids.env; echo "TG_API=$TG_API" >> ~/tc-ids.env

echo "== Application Load Balancer"
ALB=$(aws elbv2 create-load-balancer --name tc-alb --type application --scheme internet-facing \
  --subnets $PUB_A $PUB_B --security-groups $SG_ALB --query 'LoadBalancers[0].LoadBalancerArn' --output text)
echo "ALB=$ALB" >> ~/tc-ids.env
aws elbv2 modify-load-balancer-attributes --load-balancer-arn $ALB --attributes \
  Key=routing.http.drop_invalid_header_fields.enabled,Value=true >/dev/null

add_api_rule() {
  aws elbv2 create-rule --listener-arn $1 --priority 10 \
    --conditions Field=path-pattern,Values='/api/*' --actions Type=forward,TargetGroupArn=$TG_API >/dev/null
}
if [ -n "${CERT_ARN:-}" ]; then
  L443=$(aws elbv2 create-listener --load-balancer-arn $ALB --protocol HTTPS --port 443 --certificates CertificateArn=$CERT_ARN \
    --ssl-policy ELBSecurityPolicy-TLS13-1-2-2021-06 --default-actions Type=forward,TargetGroupArn=$TG_CLIENT \
    --query 'Listeners[0].ListenerArn' --output text)
  add_api_rule $L443
  aws elbv2 create-listener --load-balancer-arn $ALB --protocol HTTP --port 80 \
    --default-actions 'Type=redirect,RedirectConfig={Protocol=HTTPS,Port=443,StatusCode=HTTP_301}' >/dev/null
  echo "L443=$L443" >> ~/tc-ids.env
  echo "  HTTPS listener with ACM certificate + HTTP->HTTPS redirect"
else
  L80=$(aws elbv2 create-listener --load-balancer-arn $ALB --protocol HTTP --port 80 \
    --default-actions Type=forward,TargetGroupArn=$TG_CLIENT --query 'Listeners[0].ListenerArn' --output text)
  add_api_rule $L80
  echo "L80=$L80" >> ~/tc-ids.env
  echo "  HTTP listener (add HTTPS later, see RUNBOOK step 4)"
fi
aws elbv2 wait load-balancer-available --load-balancer-arns $ALB

echo "== Services (private subnets, no public IP, rolling deploy with automatic rollback)"
NET="awsvpcConfiguration={subnets=[$PRV_A,$PRV_B],assignPublicIp=DISABLED,securityGroups=[%s]}"
DEPLOY='deploymentCircuitBreaker={enable=true,rollback=true},maximumPercent=200,minimumHealthyPercent=50'
aws ecs create-service --cluster tc-cluster --service-name tc-client-svc --task-definition tc-client \
  --desired-count 2 --launch-type FARGATE --network-configuration "$(printf "$NET" "$SG_CLIENT")" \
  --load-balancers targetGroupArn=$TG_CLIENT,containerName=client,containerPort=80 \
  --deployment-configuration "$DEPLOY" --health-check-grace-period-seconds 30 >/dev/null
aws ecs create-service --cluster tc-cluster --service-name tc-api-svc --task-definition tc-api \
  --desired-count 2 --launch-type FARGATE --network-configuration "$(printf "$NET" "$SG_API")" \
  --load-balancers targetGroupArn=$TG_API,containerName=api,containerPort=8000 \
  --deployment-configuration "$DEPLOY" --health-check-grace-period-seconds 60 >/dev/null
aws ecs create-service --cluster tc-cluster --service-name tc-worker-svc --task-definition tc-worker \
  --desired-count 2 --network-configuration "$(printf "$NET" "$SG_WORKER")" \
  --capacity-provider-strategy capacityProvider=FARGATE_SPOT,weight=1 \
  --deployment-configuration "$DEPLOY" >/dev/null
echo "  waiting for services to become stable (3-5 min)..."
aws ecs wait services-stable --cluster tc-cluster --services tc-client-svc tc-api-svc tc-worker-svc
DNS=$(aws elbv2 describe-load-balancers --load-balancer-arns $ALB --query 'LoadBalancers[0].DNSName' --output text)
echo "ALB_DNS=$DNS" >> ~/tc-ids.env
echo
echo "Open:  http://$DNS"
echo "Test:  curl -s http://$DNS/api/health"
