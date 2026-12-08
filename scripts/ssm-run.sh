#!/usr/bin/env bash
# ssm-run.sh - runs in CI (or on a laptop with AWS credentials). Sends scripts/deploy.sh to
# the instance(s) of one environment through SSM Run Command and waits for the result.
#
#   ssm-run.sh <staging|production> deploy sha-<40 hex>
#   ssm-run.sh <staging|production> rollback
#
# Instances are found by their Project and Environment tags, the same tags the deploy role's
# IAM policy checks, so a role can never reach another environment's instance.
# Needs: aws CLI v2, base64. Exit code: 0 success, 1 deploy failed, 2 bad input/SSM problem.
# Writes PUBLIC_IP=... and RESULT=... to $GITHUB_OUTPUT when it is set.

set -Eeuo pipefail

PROJECT="${PROJECT:-devops-assessment}"
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
DEPLOY_SCRIPT="$SCRIPT_DIR/deploy.sh"
WAIT_SECONDS="${WAIT_SECONDS:-600}"

die() { echo "[ERROR] $*" >&2; exit 2; }

env_name="${1:-}"; action="${2:-}"; tag="${3:-}"
[[ "$env_name" =~ ^(staging|production)$ ]] || die "usage: ssm-run.sh <staging|production> deploy <sha-tag> | rollback"
case "$action" in
    deploy)   [[ $# -eq 3 && "$tag" =~ ^sha-[0-9a-f]{40}$ ]] || die "deploy needs a tag like sha-<40 hex>" ;;
    rollback) [[ $# -eq 2 ]] || die "rollback takes no tag" ;;
    *)        die "action must be deploy or rollback" ;;
esac
[[ -n "${AWS_REGION:-}" ]] || die "AWS_REGION is not set"
[[ -r "$DEPLOY_SCRIPT" ]] || die "$DEPLOY_SCRIPT not found"

# The script travels base64-encoded inside one command, so no quoting or line-ending issue
# can change it. The arguments were validated above and contain only [a-z0-9-].
payload=$(base64 -w0 < "$DEPLOY_SCRIPT")
remote="echo '$payload' | base64 -d > /tmp/deploy.sh && bash /tmp/deploy.sh $action${tag:+ $tag}; rc=\$?; rm -f /tmp/deploy.sh; exit \$rc"
params=$(printf '{"commands":["%s"],"executionTimeout":["600"]}' "$remote")

echo "Sending $action${tag:+ $tag} to $PROJECT/$env_name"
command_id=$(aws ssm send-command \
    --document-name AWS-RunShellScript \
    --targets "Key=tag:Project,Values=$PROJECT" "Key=tag:Environment,Values=$env_name" \
    --parameters "$params" \
    --comment "$action $env_name ${tag:-previous}" \
    --timeout-seconds 120 \
    --max-concurrency 1 --max-errors 0 \
    --query Command.CommandId --output text)
echo "SSM command: $command_id"

# Wait until SSM has expanded the tag targets into instance invocations.
instances=""
for _ in $(seq 1 20); do
    instances=$(aws ssm list-command-invocations --command-id "$command_id" \
        --query 'CommandInvocations[].InstanceId' --output text)
    [[ -n "$instances" && "$instances" != None ]] && break
    sleep 3
done
[[ -n "$instances" && "$instances" != None ]] || die "no instance with tags Project=$PROJECT Environment=$env_name is online in SSM"

overall=0
for instance in $instances; do
    echo "Waiting for $instance ..."
    status=Pending
    deadline=$(( $(date +%s) + WAIT_SECONDS ))
    while [[ "$status" =~ ^(Pending|InProgress|Delayed)$ ]] && (( $(date +%s) < deadline )); do
        sleep 5
        status=$(aws ssm get-command-invocation --command-id "$command_id" --instance-id "$instance" \
            --query Status --output text 2>/dev/null || echo Pending)
    done

    out=$(aws ssm get-command-invocation --command-id "$command_id" --instance-id "$instance" \
        --query StandardOutputContent --output text)
    err=$(aws ssm get-command-invocation --command-id "$command_id" --instance-id "$instance" \
        --query StandardErrorContent --output text)
    echo "----- $instance: $status -----"
    printf '%s\n' "$out"
    [[ -n "$err" && "$err" != None ]] && printf 'stderr:\n%s\n' "$err" >&2

    result=$(sed -n 's/^RESULT=//p' <<< "$out" | tail -n 1)
    ip=$(sed -n 's/^PUBLIC_IP=//p' <<< "$out" | tail -n 1)
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
        echo "result=$result" >> "$GITHUB_OUTPUT"
        echo "public_ip=$ip" >> "$GITHUB_OUTPUT"
    fi

    case "$status" in
        Success) ;;
        Failed)  overall=1 ;;
        *)       echo "[ERROR] $instance ended with SSM status $status" >&2; overall=2 ;;
    esac
done

exit "$overall"
