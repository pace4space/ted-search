#!/bin/bash
set -euo pipefail

BUILD_NUM="${1:?Usage: cleanup-environment.sh <build-number> [dry-run]}"
DRY_RUN="${2:-false}"
AWS_REGION="${AWS_REGION:-ap-south-1}"
S3_BUCKET="itai-guy-ted-search-bucket"
ECR_REGISTRY="${ECR_REGISTRY:-}"
IMAGE_NAME="${IMAGE_NAME:-ted-search-project}"
PROXY_IMAGE_NAME="${PROXY_IMAGE_NAME:-ted-search-proxy}"

NAME_SUFFIX="test-${BUILD_NUM}"
STATE_KEY="terraform/ci/ted-search-${BUILD_NUM}/terraform.tfstate"
REPORT_FILE="${REPORT_FILE:-/dev/null}"

log() { echo "[cleanup-${BUILD_NUM}] $(date -u '+%H:%M:%S') $*" | tee -a "$REPORT_FILE"; }
run() {
    if [ "$DRY_RUN" = "true" ]; then
        log "DRY RUN: $*"
    else
        "$@"
    fi
}

# ── Explicitly Protected resources (Stage 0 shared infra) ────────────────
PROTECTED_INSTANCE_IDS="i-0d28567d018e16d17"
PROTECTED_S3_PREFIXES="terraform/itai/ terraform/shared/"

is_protected_instance() {
    echo "$PROTECTED_INSTANCE_IDS" | grep -qw "$1"
}

is_protected_state_key() {
    for prefix in $PROTECTED_S3_PREFIXES; do
        if [[ "$1" == *"$prefix"* ]]; then
            return 0
        fi
    done
    return 1
}

# ── Safety checks ──────────────────────────────────────────────
if ! [[ "$BUILD_NUM" =~ ^[0-9]+$ ]]; then
    log "ERROR: Build number must be a positive integer, got: $BUILD_NUM"
    exit 1
fi

if [[ "$STATE_KEY" != *"/ci/"* ]]; then
    log "ERROR: State key does not contain /ci/ — refusing to proceed"
    exit 1
fi

if is_protected_state_key "$STATE_KEY"; then
    log "ERROR: State key matches a protected prefix — refusing to proceed"
    exit 1
fi

log "Starting cleanup for build #${BUILD_NUM} (name_suffix=${NAME_SUFFIX})"
log "DRY_RUN=${DRY_RUN}"

# ── Phase 1: Terraform destroy ─────────────────────────────────
terraform_cleanup() {
    log "Checking for Terraform state at s3://${S3_BUCKET}/${STATE_KEY}"
    if ! aws s3 ls "s3://${S3_BUCKET}/${STATE_KEY}" --region "$AWS_REGION" >/dev/null 2>&1; then
        log "No Terraform state found — skipping to AWS CLI fallback"
        return 1
    fi

    log "Terraform state found — proceeding with terraform destroy"

    local ecr_account_id=""
    if [ -n "$ECR_REGISTRY" ]; then
        ecr_account_id=$(echo "$ECR_REGISTRY" | cut -d. -f1)
    else
        ecr_account_id="277207922209"
    fi

    local tfvars_file="terraform/ci-cleanup-${BUILD_NUM}.tfvars"
    cat > "$tfvars_file" <<TFVARS
region            = "${AWS_REGION}"
name_suffix       = "${NAME_SUFFIX}"
environment       = "test"
instance_type     = "t3a.micro"
key_name          = "ted-search-ic"
ecr_repo_url      = "${ECR_REGISTRY:-277207922209.dkr.ecr.ap-south-1.amazonaws.com}/${IMAGE_NAME}"
proxy_ecr_repo_url = "${ECR_REGISTRY:-277207922209.dkr.ecr.ap-south-1.amazonaws.com}/${PROXY_IMAGE_NAME}"
ecr_account_id    = "${ecr_account_id}"
image_tag         = "${BUILD_NUM}"
git_branch        = "main"
allowed_ssh_cidrs = []
TFVARS

    if [ "$DRY_RUN" = "true" ]; then
        log "DRY RUN: would terraform init + destroy with state key ${STATE_KEY}"
        rm -f "$tfvars_file"
        return 0
    fi

    cd terraform

    log "terraform init -reconfigure"
    terraform init -reconfigure \
        -backend-config="key=${STATE_KEY}" \
        -input=false >/dev/null 2>&1

    log "terraform destroy"
    if terraform destroy -auto-approve \
        -var-file="../${tfvars_file}" \
        -input=false; then
        log "Terraform destroy succeeded"
        cd ..
        rm -f "$tfvars_file"

        log "Cleaning up S3 state file"
        aws s3 rm "s3://${S3_BUCKET}/terraform/ci/ted-search-${BUILD_NUM}/" \
            --recursive --region "$AWS_REGION" 2>/dev/null || true
        return 0
    else
        log "Terraform destroy failed — falling through to AWS CLI cleanup"
        cd ..
        rm -f "$tfvars_file"
        return 1
    fi
}

# ── Phase 2: AWS CLI fallback ──────────────────────────────────
aws_cli_cleanup() {
    log "Starting AWS CLI fallback cleanup for build #${BUILD_NUM}"

    # 1. Terminate EC2 instance
    local instance_id
    instance_id=$(aws ec2 describe-instances \
        --region "$AWS_REGION" \
        --filters "Name=tag:Name,Values=ted-search-${NAME_SUFFIX}" \
                  "Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down" \
        --query 'Reservations[].Instances[].InstanceId' \
        --output text 2>/dev/null || echo "")

    if [ -n "$instance_id" ] && [ "$instance_id" != "None" ]; then
        if is_protected_instance "$instance_id"; then
            log "REFUSED: $instance_id is a protected instance (Stage 0 infra) — skipping entirely"
            return 1
        fi
        log "Terminating EC2 instance: $instance_id"
        run aws ec2 terminate-instances --instance-ids "$instance_id" --region "$AWS_REGION" >/dev/null 2>&1 || true
        if [ "$DRY_RUN" != "true" ]; then
            log "Waiting for instance termination..."
            aws ec2 wait instance-terminated --instance-ids "$instance_id" --region "$AWS_REGION" 2>/dev/null || true
        fi
    else
        log "No running EC2 instance found"
    fi

    # 2. Delete IAM resources
    local role_name="ted-search-ec2-${NAME_SUFFIX}"
    local profile_name="ted-search-ec2-${NAME_SUFFIX}"

    if aws iam get-role --role-name "$role_name" >/dev/null 2>&1; then
        log "Deleting IAM role: $role_name"
        for policy in ecr-pull cloudwatch-logs; do
            run aws iam delete-role-policy --role-name "$role_name" --policy-name "$policy" 2>/dev/null || true
        done
        run aws iam remove-role-from-instance-profile \
            --instance-profile-name "$profile_name" --role-name "$role_name" 2>/dev/null || true
        run aws iam delete-instance-profile --instance-profile-name "$profile_name" 2>/dev/null || true
        run aws iam delete-role --role-name "$role_name" 2>/dev/null || true
    fi

    # 3. Delete security groups
    for sg_pattern in "ted-search-web-${NAME_SUFFIX}" "ted-search-ssh-${NAME_SUFFIX}"; do
        local sg_id
        sg_id=$(aws ec2 describe-security-groups \
            --region "$AWS_REGION" \
            --filters "Name=group-name,Values=${sg_pattern}" \
            --query 'SecurityGroups[].GroupId' \
            --output text 2>/dev/null || echo "")

        if [ -n "$sg_id" ] && [ "$sg_id" != "None" ]; then
            log "Deleting security group: $sg_pattern ($sg_id)"
            run aws ec2 delete-security-group --group-id "$sg_id" --region "$AWS_REGION" 2>/dev/null || true
        fi
    done

    # 4. Delete networking resources
    local vpc_id
    vpc_id=$(aws ec2 describe-vpcs \
        --region "$AWS_REGION" \
        --filters "Name=tag:Name,Values=ted-search-vpc-${NAME_SUFFIX}" \
        --query 'Vpcs[].VpcId' \
        --output text 2>/dev/null || echo "")

    if [ -n "$vpc_id" ] && [ "$vpc_id" != "None" ]; then
        log "Cleaning up VPC: $vpc_id"

        local subnet_id
        subnet_id=$(aws ec2 describe-subnets \
            --region "$AWS_REGION" \
            --filters "Name=vpc-id,Values=${vpc_id}" "Name=tag:Name,Values=ted-search-public-${NAME_SUFFIX}" \
            --query 'Subnets[].SubnetId' \
            --output text 2>/dev/null || echo "")

        local rt_id
        rt_id=$(aws ec2 describe-route-tables \
            --region "$AWS_REGION" \
            --filters "Name=vpc-id,Values=${vpc_id}" "Name=tag:Name,Values=ted-search-rt-public-${NAME_SUFFIX}" \
            --query 'RouteTables[].RouteTableId' \
            --output text 2>/dev/null || echo "")

        if [ -n "$rt_id" ] && [ "$rt_id" != "None" ]; then
            local assoc_id
            assoc_id=$(aws ec2 describe-route-tables \
                --region "$AWS_REGION" \
                --route-table-ids "$rt_id" \
                --query 'RouteTables[].Associations[?!Main].RouteTableAssociationId' \
                --output text 2>/dev/null || echo "")
            if [ -n "$assoc_id" ] && [ "$assoc_id" != "None" ]; then
                run aws ec2 disassociate-route-table --association-id "$assoc_id" --region "$AWS_REGION" 2>/dev/null || true
            fi
            run aws ec2 delete-route-table --route-table-id "$rt_id" --region "$AWS_REGION" 2>/dev/null || true
        fi

        local igw_id
        igw_id=$(aws ec2 describe-internet-gateways \
            --region "$AWS_REGION" \
            --filters "Name=attachment.vpc-id,Values=${vpc_id}" \
            --query 'InternetGateways[].InternetGatewayId' \
            --output text 2>/dev/null || echo "")

        if [ -n "$igw_id" ] && [ "$igw_id" != "None" ]; then
            run aws ec2 detach-internet-gateway --internet-gateway-id "$igw_id" --vpc-id "$vpc_id" --region "$AWS_REGION" 2>/dev/null || true
            run aws ec2 delete-internet-gateway --internet-gateway-id "$igw_id" --region "$AWS_REGION" 2>/dev/null || true
        fi

        if [ -n "$subnet_id" ] && [ "$subnet_id" != "None" ]; then
            run aws ec2 delete-subnet --subnet-id "$subnet_id" --region "$AWS_REGION" 2>/dev/null || true
        fi

        run aws ec2 delete-vpc --vpc-id "$vpc_id" --region "$AWS_REGION" 2>/dev/null || true
    fi

    # 5. Clean up S3 state file (if it exists)
    run aws s3 rm "s3://${S3_BUCKET}/terraform/ci/ted-search-${BUILD_NUM}/" \
        --recursive --region "$AWS_REGION" 2>/dev/null || true

    log "AWS CLI fallback cleanup completed"
}

# ── Main ───────────────────────────────────────────────────────
if terraform_cleanup; then
    log "SUCCESS: Build #${BUILD_NUM} cleaned up via Terraform"
else
    aws_cli_cleanup
    log "SUCCESS: Build #${BUILD_NUM} cleaned up via AWS CLI fallback"
fi
