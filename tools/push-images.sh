#!/usr/bin/env bash
# First image build + push to ECR (run once in CloudShell; after this, GitHub Actions does it).
#   bash tools/push-images.sh
set -euo pipefail
cd "$(dirname "$0")/.."
REGION=${REGION:-us-east-1}
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
REG=$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com
aws ecr get-login-password --region $REGION | docker login --username AWS --password-stdin $REG
docker build -t $REG/tc-server:latest app/server
docker build -t $REG/tc-client:latest app/client
docker push $REG/tc-server:latest
docker push $REG/tc-client:latest
echo "Pushed. Check ECR > tc-server > Images for the scan results."
