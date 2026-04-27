#!/bin/bash
set -e

REGION="${AWS_REGION:-ap-south-1}"
ECR_ACCOUNT="${ECR_ACCOUNT_ID:-277207922209}"
REPO="${ECR_ACCOUNT}.dkr.ecr.${REGION}.amazonaws.com/ted-search-project"

echo "=== Authenticating to ECR (${ECR_ACCOUNT} / ${REGION}) ==="
aws ecr get-login-password --region "$REGION" \
  | docker login --username AWS --password-stdin "${ECR_ACCOUNT}.dkr.ecr.${REGION}.amazonaws.com"

echo "=== Building ted-app image ==="
docker build --target ted-app -t "${REPO}:app" .

echo "=== Building ted-proxy image ==="
docker build --target ted-proxy -t "${REPO}:proxy" .

echo "=== Pushing ted-app ==="
docker push "${REPO}:app"

echo "=== Pushing ted-proxy ==="
docker push "${REPO}:proxy"

echo "=== Done ==="
echo "Images pushed:"
echo "  ${REPO}:app"
echo "  ${REPO}:proxy"
