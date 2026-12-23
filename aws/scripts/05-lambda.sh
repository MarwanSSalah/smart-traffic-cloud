#!/usr/bin/env bash
# BONUS - Lambda + S3: evidence photo uploaded -> Lambda -> metric + SNS alert
#   bash aws/scripts/05-lambda.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
REGION=${REGION:-us-east-1}; export AWS_DEFAULT_REGION=$REGION
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
EVID=tc-evidence-$ACCOUNT_ID
FN=tc-evidence-alert
OPS=arn:aws:sns:$REGION:$ACCOUNT_ID:tc-ops-alerts

(cd aws/lambda/evidence_alert && rm -f /tmp/fn.zip && zip -q /tmp/fn.zip lambda_function.py)

if aws lambda get-function --function-name $FN >/dev/null 2>&1; then
  aws lambda update-function-code --function-name $FN --zip-file fileb:///tmp/fn.zip >/dev/null
  echo "updated $FN"
else
  aws lambda create-function --function-name $FN --runtime python3.13 --handler lambda_function.lambda_handler \
    --role arn:aws:iam::$ACCOUNT_ID:role/tc-lambda-alert-role --zip-file fileb:///tmp/fn.zip \
    --timeout 15 --memory-size 128 \
    --environment "Variables={OPS_TOPIC_ARN=$OPS,ALERT_ALL=false}" >/dev/null
  echo "created $FN"
  aws lambda wait function-active-v2 --function-name $FN
fi

aws lambda add-permission --function-name $FN --statement-id s3-evidence-invoke \
  --action lambda:InvokeFunction --principal s3.amazonaws.com \
  --source-arn arn:aws:s3:::$EVID --source-account $ACCOUNT_ID >/dev/null 2>&1 || true

aws s3api put-bucket-notification-configuration --bucket $EVID --notification-configuration "{
  \"LambdaFunctionConfigurations\":[{\"Id\":\"evidence-alert\",
   \"LambdaFunctionArn\":\"arn:aws:lambda:$REGION:$ACCOUNT_ID:function:$FN\",
   \"Events\":[\"s3:ObjectCreated:*\"],
   \"Filter\":{\"Key\":{\"FilterRules\":[{\"Name\":\"prefix\",\"Value\":\"evidence/\"}]}}}]}"
echo "S3 -> Lambda trigger set on s3://$EVID/evidence/"
