#!/usr/bin/env bash
# STEP 2b - Managed services used by the app (run in CloudShell after 01-iam.sh)
#   OPS_EMAIL=you@example.com bash aws/scripts/03-services.sh
# Creates: ECR repos, log groups, S3 evidence + assets buckets, SQS + DLQ,
#          SNS topics (+ email subscriptions), post-quantum key secret.
set -euo pipefail
cd "$(dirname "$0")/../.."
REGION=${REGION:-us-east-1}
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
OPS_EMAIL=${OPS_EMAIL:?set OPS_EMAIL=your@email}
EVID=tc-evidence-$ACCOUNT_ID
ASSETS=tc-assets-$ACCOUNT_ID
export AWS_DEFAULT_REGION=$REGION

echo "== ECR repositories (scan on push, immutable-friendly)"
for r in tc-server tc-client; do
  aws ecr create-repository --repository-name $r --image-scanning-configuration scanOnPush=true \
    --encryption-configuration encryptionType=AES256 >/dev/null 2>&1 && echo "  created $r" || echo "  $r exists"
  aws ecr put-lifecycle-policy --repository-name $r --lifecycle-policy-text \
    '{"rules":[{"rulePriority":1,"description":"keep last 10","selection":{"tagStatus":"any","countType":"imageCountMoreThan","countNumber":10},"action":{"type":"expire"}}]}' >/dev/null
done

echo "== CloudWatch log groups (14-day retention)"
for g in /ecs/tc-client /ecs/tc-api /ecs/tc-worker /aws/lambda/tc-evidence-alert; do
  aws logs create-log-group --log-group-name $g 2>/dev/null || true
  aws logs put-retention-policy --log-group-name $g --retention-in-days 14
  echo "  $g"
done

echo "== S3 evidence bucket: private, encrypted, versioned, lifecycle"
aws s3api create-bucket --bucket $EVID >/dev/null 2>&1 || true
aws s3api put-public-access-block --bucket $EVID --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption --bucket $EVID --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
aws s3api put-bucket-versioning --bucket $EVID --versioning-configuration Status=Enabled
aws s3api put-bucket-lifecycle-configuration --bucket $EVID --lifecycle-configuration '{
  "Rules":[{"ID":"evidence-retention","Status":"Enabled","Filter":{"Prefix":"evidence/"},
    "Transitions":[{"Days":30,"StorageClass":"GLACIER_IR"}],
    "Expiration":{"Days":365},
    "NoncurrentVersionExpiration":{"NoncurrentDays":30}}]}'
aws s3api put-bucket-policy --bucket $EVID --policy "{
  \"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"DenyInsecureTransport\",\"Effect\":\"Deny\",\"Principal\":\"*\",
  \"Action\":\"s3:*\",\"Resource\":[\"arn:aws:s3:::$EVID\",\"arn:aws:s3:::$EVID/*\"],
  \"Condition\":{\"Bool\":{\"aws:SecureTransport\":\"false\"}}}]}"
echo "  $EVID"

echo "== S3 assets bucket (BONUS: public website images only)"
aws s3api create-bucket --bucket $ASSETS >/dev/null 2>&1 || true
aws s3api put-public-access-block --bucket $ASSETS --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false
aws s3api put-bucket-policy --bucket $ASSETS --policy "{
  \"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"PublicReadAssetsOnly\",\"Effect\":\"Allow\",\"Principal\":\"*\",
  \"Action\":\"s3:GetObject\",\"Resource\":\"arn:aws:s3:::$ASSETS/assets/*\"}]}"
aws s3 cp app/client/html/assets/ s3://$ASSETS/assets/ --recursive --cache-control max-age=3600
echo "  https://$ASSETS.s3.amazonaws.com/assets/logo.svg"

echo "== SQS ingestion queue + dead-letter queue"
DLQ_URL=$(aws sqs create-queue --queue-name tc-violations-dlq --attributes MessageRetentionPeriod=1209600,SqsManagedSseEnabled=true --query QueueUrl --output text)
DLQ_ARN=$(aws sqs get-queue-attributes --queue-url $DLQ_URL --attribute-names QueueArn --query Attributes.QueueArn --output text)
cat > /tmp/q.json <<EOF
{"VisibilityTimeout":"60","ReceiveMessageWaitTimeSeconds":"20","SqsManagedSseEnabled":"true",
 "RedrivePolicy":"{\"deadLetterTargetArn\":\"$DLQ_ARN\",\"maxReceiveCount\":\"3\"}"}
EOF
aws sqs create-queue --queue-name tc-violations --attributes file:///tmp/q.json --query QueueUrl --output text

echo "== SNS topics"
CIT=$(aws sns create-topic --name tc-citations --query TopicArn --output text)
OPS=$(aws sns create-topic --name tc-ops-alerts --query TopicArn --output text)
aws sns subscribe --topic-arn $CIT --protocol email --notification-endpoint "$OPS_EMAIL" >/dev/null
aws sns subscribe --topic-arn $OPS --protocol email --notification-endpoint "$OPS_EMAIL" >/dev/null
echo "  $CIT (driver citations - mock: goes to your email)"
echo "  $OPS (operator alerts)"
echo "  >> Open your email and CONFIRM both subscriptions <<"

echo "== Post-quantum ML-KEM-768 key pair -> Secrets Manager"
if aws secretsmanager describe-secret --secret-id tc/pq-keys >/dev/null 2>&1; then
  echo "  tc/pq-keys exists"
else
  pip3 install -q kyber-py
  python3 tools/gen_pq_keys.py
fi
echo "Done."
