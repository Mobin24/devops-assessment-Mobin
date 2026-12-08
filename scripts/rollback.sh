#!/usr/bin/env bash
# rollback.sh - manual rollback of one environment to its previous image tag.
#
#   AWS_REGION=ap-southeast-1 scripts/rollback.sh staging
#
# Same path as a deploy: scripts/deploy.sh is sent through SSM (by ssm-run.sh) with the
# "rollback" action, so it uses the same input checks, host lock and smoke test. The
# previous tag is the one recorded on the instance in /opt/app/state/previous_tag.
# Running it twice toggles back to the version you started from.
#
# CI runs it from the cd-main.yml workflow_dispatch (action: rollback).

set -euo pipefail

if [[ $# -ne 1 || ! "$1" =~ ^(staging|production)$ ]]; then
    echo "usage: rollback.sh <staging|production>" >&2
    exit 2
fi

exec "$(dirname -- "${BASH_SOURCE[0]}")/ssm-run.sh" "$1" rollback
