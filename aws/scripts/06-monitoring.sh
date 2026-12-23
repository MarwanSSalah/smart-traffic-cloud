#!/usr/bin/env bash
# STEP 5 - Monitoring: CloudWatch dashboard + alarms (-> email via SNS)
#   bash tools/configure.sh   (fills the ALB name in the dashboard)
#   bash aws/scripts/06-monitoring.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
REGION=${REGION:-us-east-1}; export AWS_DEFAULT_REGION=$REGION
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
OPS=arn:aws:sns:$REGION:$ACCOUNT_ID:tc-ops-alerts
ALB_DIM=$(aws elbv2 describe-load-balancers --names tc-alb --query 'LoadBalancers[0].LoadBalancerArn' --output text | sed 's#.*:loadbalancer/##')

if grep -q "__ALB_DIM__" aws/cloudwatch/dashboard.json; then sed -i "s#__ALB_DIM__#$ALB_DIM#g" aws/cloudwatch/dashboard.json; fi
aws cloudwatch put-dashboard --dashboard-name SmartTraffic-Operations --dashboard-body file://aws/cloudwatch/dashboard.json
echo "Dashboard: https://$REGION.console.aws.amazon.com/cloudwatch/home?region=$REGION#dashboards/dashboard/SmartTraffic-Operations"

alarm() { aws cloudwatch put-metric-alarm --alarm-actions $OPS --ok-actions $OPS --treat-missing-data notBreaching "$@"; }
alarm --alarm-name tc-api-5xx --namespace AWS/ApplicationELB --metric-name HTTPCode_Target_5XX_Count \
  --dimensions Name=LoadBalancer,Value=$ALB_DIM --statistic Sum --period 60 --evaluation-periods 1 \
  --threshold 5 --comparison-operator GreaterThanOrEqualToThreshold --alarm-description "API returning 5xx"
alarm --alarm-name tc-queue-backlog --namespace AWS/SQS --metric-name ApproximateNumberOfMessagesVisible \
  --dimensions Name=QueueName,Value=tc-violations --statistic Maximum --period 60 --evaluation-periods 2 \
  --threshold 100 --comparison-operator GreaterThanThreshold --alarm-description "Workers falling behind"
alarm --alarm-name tc-dlq-not-empty --namespace AWS/SQS --metric-name ApproximateNumberOfMessagesVisible \
  --dimensions Name=QueueName,Value=tc-violations-dlq --statistic Maximum --period 60 --evaluation-periods 1 \
  --threshold 0 --comparison-operator GreaterThanThreshold --alarm-description "Failed violations in DLQ"
alarm --alarm-name tc-unhealthy-targets --namespace AWS/ApplicationELB --metric-name UnHealthyHostCount \
  --dimensions Name=LoadBalancer,Value=$ALB_DIM Name=TargetGroup,Value=$(aws elbv2 describe-target-groups --names tc-api-tg --query 'TargetGroups[0].TargetGroupArn' --output text | sed 's#.*:##') \
  --statistic Maximum --period 60 --evaluation-periods 1 --threshold 0 --comparison-operator GreaterThanThreshold \
  --alarm-description "An API task failed its health check"
echo "Alarms created: tc-api-5xx, tc-queue-backlog, tc-dlq-not-empty, tc-unhealthy-targets"

echo "== Auto scaling for the API (horizontal scaling, 2..4 tasks, CPU target 50%)"
aws application-autoscaling register-scalable-target --service-namespace ecs \
  --resource-id service/tc-cluster/tc-api-svc --scalable-dimension ecs:service:DesiredCount \
  --min-capacity 2 --max-capacity 4
aws application-autoscaling put-scaling-policy --service-namespace ecs \
  --resource-id service/tc-cluster/tc-api-svc --scalable-dimension ecs:service:DesiredCount \
  --policy-name tc-api-cpu50 --policy-type TargetTrackingScaling \
  --target-tracking-scaling-policy-configuration \
  '{"TargetValue":50,"PredefinedMetricSpecification":{"PredefinedMetricType":"ECSServiceAverageCPUUtilization"},"ScaleOutCooldown":60,"ScaleInCooldown":120}' >/dev/null
echo "Done."
