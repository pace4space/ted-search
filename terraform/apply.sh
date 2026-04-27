#!/bin/bash
set -e

# Get current git branch from the repo root
REPO_ROOT="$(git rev-parse --show-toplevel)"
CURRENT_BRANCH=$(cd "$REPO_ROOT" && git rev-parse --abbrev-ref HEAD)

echo "=== Deploying from branch: $CURRENT_BRANCH ==="

# Export as terraform variable
export TF_VAR_git_branch="$CURRENT_BRANCH"

# Run terraform apply
terraform apply -var-file=terraform.tfvars -var-file=secrets.tfvars "$@"
