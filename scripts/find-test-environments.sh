#!/bin/bash
set -euo pipefail

AWS_REGION="${AWS_REGION:-ap-south-1}"
MODE="${1:-report}"
MAX_AGE_MINUTES="${2:-60}"

PROTECTED_INSTANCE_IDS="i-0d28567d018e16d17"

INSTANCES_JSON=$(aws ec2 describe-instances \
    --region "$AWS_REGION" \
    --filters \
        "Name=tag:Project,Values=ted-search" \
        "Name=tag:Environment,Values=test" \
        "Name=tag:ManagedBy,Values=terraform" \
        "Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down" \
    --query 'Reservations[].Instances[].{
        InstanceId: InstanceId,
        Name: Tags[?Key==`Name`]|[0].Value,
        LaunchTime: LaunchTime,
        State: State.Name,
        PublicIp: PublicIpAddress
    }' \
    --output json 2>/dev/null || echo "[]")

NOW_EPOCH=$(date +%s)
ENV_COUNT=0
ORPHAN_COUNT=0

report_header() {
    printf "%-30s %-22s %-10s %-10s %-16s %s\n" \
        "NAME" "INSTANCE ID" "STATE" "AGE" "PUBLIC IP" "STATUS"
    printf '%0.s─' {1..110}
    echo
}

report_row() {
    local name="$1" id="$2" state="$3" age_min="$4" ip="$5"
    local age_str status

    if [ "$age_min" -ge 60 ]; then
        age_str="$((age_min / 60))h $((age_min % 60))m"
    else
        age_str="${age_min}m"
    fi

    if [ "$age_min" -gt "$MAX_AGE_MINUTES" ]; then
        status="ORPHANED"
    elif [ "$age_min" -gt 30 ]; then
        status="WARNING"
    else
        status="OK"
    fi

    printf "%-30s %-22s %-10s %-10s %-16s %s\n" \
        "$name" "$id" "$state" "$age_str" "${ip:-N/A}" "$status"
}

if [ "$MODE" = "report" ]; then
    echo "============================================"
    echo "TED Search Test Environment Report"
    echo "Time: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    echo "Region: $AWS_REGION"
    echo "============================================"
    echo
fi

INSTANCE_COUNT=$(echo "$INSTANCES_JSON" | python3 -c "import sys,json; print(len(json.load(sys.stdin)))" 2>/dev/null || echo "0")

if [ "$INSTANCE_COUNT" -eq 0 ]; then
    if [ "$MODE" = "report" ]; then
        echo "No active test environments found."
    fi
    exit 0
fi

if [ "$MODE" = "report" ]; then
    report_header
fi

while IFS='|' read -r NAME INSTANCE_ID STATE LAUNCH_TIME PUBLIC_IP; do

    if echo "$PROTECTED_INSTANCE_IDS" | grep -qw "$INSTANCE_ID"; then
        if [ "$MODE" = "report" ]; then
            echo "PROTECTED (Stage 0 infra): $NAME ($INSTANCE_ID) — skipped"
        fi
        continue
    fi

    if ! echo "$NAME" | grep -qE '^ted-search-test-[0-9]+$'; then
        if [ "$MODE" = "report" ]; then
            echo "SKIPPED (name doesn't match pattern): $NAME ($INSTANCE_ID)"
        fi
        continue
    fi

    BUILD_NUM=$(echo "$NAME" | grep -oE '[0-9]+$')

    if [ -z "$LAUNCH_TIME" ]; then
        continue
    fi

    LAUNCH_EPOCH=$(date -d "$LAUNCH_TIME" +%s 2>/dev/null || echo "0")
    if [ "$LAUNCH_EPOCH" -eq 0 ]; then
        continue
    fi

    AGE_SECONDS=$((NOW_EPOCH - LAUNCH_EPOCH))
    AGE_MINUTES=$((AGE_SECONDS / 60))
    ENV_COUNT=$((ENV_COUNT + 1))

    case "$MODE" in
        report)
            report_row "$NAME" "$INSTANCE_ID" "$STATE" "$AGE_MINUTES" "$PUBLIC_IP"
            ;;
        orphans)
            if [ "$AGE_MINUTES" -gt "$MAX_AGE_MINUTES" ]; then
                echo "$BUILD_NUM"
                ORPHAN_COUNT=$((ORPHAN_COUNT + 1))
            fi
            ;;
    esac
done < <(echo "$INSTANCES_JSON" | python3 -c "
import sys, json
instances = json.load(sys.stdin)
for inst in instances:
    name = inst.get('Name') or 'N/A'
    iid = inst.get('InstanceId') or 'N/A'
    launch = inst.get('LaunchTime') or ''
    state = inst.get('State') or 'N/A'
    ip = inst.get('PublicIp') or ''
    print(f'{name}|{iid}|{state}|{launch}|{ip}')
")

if [ "$MODE" = "report" ]; then
    echo
    echo "Total test environments: $ENV_COUNT"
fi
