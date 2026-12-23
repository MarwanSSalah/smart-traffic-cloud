#!/usr/bin/env bash
# STEP 5 - Design-for-failure evidence. Run in CloudShell.
#   APP_URL=https://traffic.<your-domain> bash tools/chaos.sh 1     # kill an API task
#   APP_URL=https://traffic.<your-domain> bash tools/chaos.sh 2     # kill ALL workers, no data lost
#   bash tools/chaos.sh 3                                           # poison message -> DLQ
set -euo pipefail
REGION=${REGION:-us-east-1}; export AWS_DEFAULT_REGION=$REGION
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
Q=https://sqs.$REGION.amazonaws.com/$ACCOUNT_ID/tc-violations
DLQ=https://sqs.$REGION.amazonaws.com/$ACCOUNT_ID/tc-violations-dlq
ts() { date +%H:%M:%S; }

case "${1:-}" in
1)
  echo "== Test 1: stop one API task while traffic is flowing"
  T=$(aws ecs list-tasks --cluster tc-cluster --service-name tc-api-svc --query 'taskArns[0]' --output text)
  ( for i in $(seq 1 40); do
      echo "$(ts) $(curl -s -o /dev/null -w '%{http_code}' -m 5 ${APP_URL:?}/api/health) served-by=$(curl -s -m 5 -D - -o /dev/null $APP_URL/api/health | grep -i x-served-by | tr -d '\r' | cut -d' ' -f2)"
      sleep 1.5; done ) &
  sleep 5
  echo "$(ts) >>> STOPPING TASK ${T##*/}"
  aws ecs stop-task --cluster tc-cluster --task $T --reason "chaos test: simulated crash" >/dev/null
  wait
  echo "== ECS events (replacement task started automatically):"
  aws ecs describe-services --cluster tc-cluster --services tc-api-svc --query 'services[0].events[0:5].[createdAt,message]' --output table
  ;;
2)
  echo "== Test 2: all workers down -> events wait safely in SQS -> workers return -> backlog drains"
  aws ecs update-service --cluster tc-cluster --service tc-worker-svc --desired-count 0 >/dev/null
  echo "$(ts) workers scaled to 0, waiting 40s for tasks to stop"; sleep 40
  for i in $(seq 1 15); do
    curl -s -o /dev/null -X POST "${APP_URL:?}/api/violations" -H 'Content-Type: application/json' \
      -d "{\"camera_id\":\"CAM-CHAOS\",\"intersection\":\"Chaos Test\",\"plate\":\"LDM 1791\",\"type\":\"RED_LIGHT\"}"
  done
  sleep 5
  echo "$(ts) queue depth while workers are down: $(aws sqs get-queue-attributes --queue-url $Q --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text)"
  aws ecs update-service --cluster tc-cluster --service tc-worker-svc --desired-count 2 >/dev/null
  echo "$(ts) workers scaled back to 2"
  for i in $(seq 1 12); do
    sleep 15
    echo "$(ts) queue depth: $(aws sqs get-queue-attributes --queue-url $Q --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text)"
  done
  ;;
3)
  echo "== Test 3: a broken message is retried 3 times, then moved to the dead-letter queue"
  aws sqs send-message --queue-url $Q --message-body '{"this is":"not a valid violation"}' >/dev/null
  echo "$(ts) poison message sent; waiting ~4 min (3 receives x 60s visibility timeout)"
  for i in $(seq 1 10); do
    sleep 30
    echo "$(ts) DLQ depth: $(aws sqs get-queue-attributes --queue-url $DLQ --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text)"
  done
  ;;
*) echo "usage: APP_URL=https://... bash tools/chaos.sh 1|2|3"; exit 1;;
esac
