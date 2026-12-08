#!/usr/bin/env bash
# deploy.sh - runs ON the EC2 instance (sent by scripts/ssm-run.sh through SSM Run Command).
#
#   deploy.sh deploy sha-<40 hex>   start this image tag; on a failed smoke test go back
#   deploy.sh rollback              go back to the previous tag
#
# Nothing is installed on the instance ahead of time: this file is sent with every command.
# Settings (registry, container name, ports) come from /opt/app/app.env, written by
# Terraform user data. State lives in /opt/app/state:
#   current_tag   tag that is running now
#   previous_tag  tag that ran before it (rollback target)
#
# Exit codes: 0 deployed, 1 failed (rolled back if possible), 2 bad input or setup problem.
# The last lines are machine-readable for CI: RESULT=..., IMAGE_TAG=..., PUBLIC_IP=...

set -Eeuo pipefail

readonly APP_ENV_FILE=/opt/app/app.env
readonly STATE_DIR=/opt/app/state
readonly LOCK_FILE=$STATE_DIR/deploy.lock
readonly OLD_SUFFIX=-previous
readonly SMOKE_ATTEMPTS=20   # x 3 s = 60 s for the app to answer /health
readonly SMOKE_DELAY=3

log() { echo "[$(date -u +%H:%M:%S)] $*"; }
die() { echo "[ERROR] $*" >&2; echo "RESULT=error"; exit 2; }
trap 'echo "[ERROR] line $LINENO: $BASH_COMMAND" >&2; echo "RESULT=error"; exit 2' ERR

# --- Input ---------------------------------------------------------------------------------
readonly TAG_RE='^sha-[0-9a-f]{40}$'
action="${1:-}"
case "$action" in
    deploy)
        [[ $# -eq 2 ]] || die "usage: deploy.sh deploy sha-<40 hex> | deploy.sh rollback"
        [[ "$2" =~ $TAG_RE ]] || die "image tag must be sha- followed by 40 hex characters, got '$2'"
        target_tag="$2"
        ;;
    rollback)
        [[ $# -eq 1 ]] || die "usage: deploy.sh rollback"
        ;;
    *) die "usage: deploy.sh deploy sha-<40 hex> | deploy.sh rollback" ;;
esac

[[ $EUID -eq 0 ]] || die "must run as root (SSM Run Command does)"
[[ -r "$APP_ENV_FILE" ]] || die "$APP_ENV_FILE missing: was the instance created by terraform/infra?"

# app.env is written by Terraform, owned by root. Read it as data (no source/eval) and
# check every value before using it.
declare -A cfg=()
while IFS='=' read -r key value; do
    [[ -z "$key" || "$key" == \#* ]] && continue
    cfg["$key"]="$value"
done < "$APP_ENV_FILE"

AWS_REGION="${cfg[AWS_REGION]:-}"
APP_ENVIRONMENT="${cfg[APP_ENVIRONMENT]:-}"
ECR_REPOSITORY_URL="${cfg[ECR_REPOSITORY_URL]:-}"
CONTAINER_NAME="${cfg[CONTAINER_NAME]:-}"
HOST_PORT="${cfg[HOST_PORT]:-}"
CONTAINER_PORT="${cfg[CONTAINER_PORT]:-}"
export DOCKER_CONFIG="${cfg[DOCKER_CONFIG]:-/opt/app/docker}"

[[ "$AWS_REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]$ ]] || die "bad AWS_REGION '$AWS_REGION' in $APP_ENV_FILE"
[[ "$APP_ENVIRONMENT" =~ ^(staging|production)$ ]] || die "bad APP_ENVIRONMENT '$APP_ENVIRONMENT'"
[[ "$ECR_REPOSITORY_URL" =~ ^[0-9]{12}\.dkr\.ecr\.[a-z0-9-]+\.amazonaws\.com/[a-z0-9._/-]+$ ]] || die "bad ECR_REPOSITORY_URL"
[[ "$CONTAINER_NAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}$ ]] || die "bad CONTAINER_NAME '$CONTAINER_NAME'"
[[ "$HOST_PORT" =~ ^[0-9]{1,5}$ && "$HOST_PORT" -ge 1 && "$HOST_PORT" -le 65535 ]] || die "bad HOST_PORT"
[[ "$CONTAINER_PORT" =~ ^[0-9]{1,5}$ && "$CONTAINER_PORT" -ge 1 && "$CONTAINER_PORT" -le 65535 ]] || die "bad CONTAINER_PORT"
command -v docker >/dev/null || die "docker is not installed"
command -v curl >/dev/null || die "curl is not installed"

readonly OLD_NAME="${CONTAINER_NAME}${OLD_SUFFIX}"

# --- Helpers ---------------------------------------------------------------------------------
read_state() { [[ -f "$STATE_DIR/$1" ]] && tr -d '[:space:]' < "$STATE_DIR/$1" || true; }
write_state() { printf '%s\n' "$2" > "$STATE_DIR/$1.tmp" && mv -f "$STATE_DIR/$1.tmp" "$STATE_DIR/$1"; }

container_exists() { docker container inspect "$1" >/dev/null 2>&1; }

public_ip() {
    # IMDSv2: get a session token first, then read the address.
    local token
    token=$(curl -sf -m 2 -X PUT http://169.254.169.254/latest/api/token \
        -H 'X-aws-ec2-metadata-token-ttl-seconds: 60') || return 0
    curl -sf -m 2 -H "X-aws-ec2-metadata-token: $token" \
        http://169.254.169.254/latest/meta-data/public-ipv4 || true
}

# The ONLY place with the docker run flags used by deployments. (User data has a copy for
# the very first boot; keep both in step.)
start_container() {
    local name="$1" tag="$2"
    docker run -d \
        --name "$name" \
        --restart unless-stopped \
        -p "${HOST_PORT}:${CONTAINER_PORT}" \
        -e ENVIRONMENT="$APP_ENVIRONMENT" \
        --read-only --tmpfs /tmp \
        --cap-drop ALL --security-opt no-new-privileges:true \
        --memory 256m --cpus 0.5 \
        "${ECR_REPOSITORY_URL}:${tag}" >/dev/null
}

smoke_test() {
    local i
    for (( i = 1; i <= SMOKE_ATTEMPTS; i++ )); do
        if curl -sf -m 3 "http://127.0.0.1:${HOST_PORT}/health" >/dev/null; then
            log "smoke test passed (attempt $i)"
            return 0
        fi
        # Stop early if the container died or is in a crash loop (restart policy).
        if [[ "$(docker inspect -f '{{.State.Running}} {{.RestartCount}}' "$CONTAINER_NAME" 2>/dev/null)" != "true 0" ]]; then
            log "container exited or restarted: the app crashed on start"
            return 1
        fi
        sleep "$SMOKE_DELAY"
    done
    log "smoke test failed after $((SMOKE_ATTEMPTS * SMOKE_DELAY)) s"
    return 1
}

# Keep only the images of the current and previous tag; old ones fill the small disk.
prune_images() {
    local keep1="$1" keep2="$2" ref
    while read -r ref; do
        [[ "$ref" == "${ECR_REPOSITORY_URL}:${keep1}" || "$ref" == "${ECR_REPOSITORY_URL}:${keep2}" ]] && continue
        docker image rm "$ref" >/dev/null 2>&1 || true
    done < <(docker image ls --format '{{.Repository}}:{{.Tag}}' "$ECR_REPOSITORY_URL")
}

finish() {
    # $1 result, $2 tag now running, $3 exit code
    echo "RESULT=$1"
    echo "IMAGE_TAG=$2"
    echo "PUBLIC_IP=$(public_ip)"
    exit "$3"
}

# --- Main ------------------------------------------------------------------------------------
install -d -m 0700 "$STATE_DIR"
exec 9>"$LOCK_FILE"
flock -w 120 9 || die "another deploy or rollback is still running on this host"

current_tag=$(read_state current_tag)
previous_tag=$(read_state previous_tag)

if [[ "$action" == rollback ]]; then
    [[ -n "$previous_tag" ]] || die "no previous tag recorded, nothing to roll back to"
    target_tag="$previous_tag"
fi

log "environment=$APP_ENVIRONMENT action=$action current=${current_tag:-none} target=$target_tag"

if [[ "$action" == deploy && "$target_tag" == "$current_tag" ]] && container_exists "$CONTAINER_NAME" \
    && curl -sf -m 3 "http://127.0.0.1:${HOST_PORT}/health" >/dev/null; then
    log "$target_tag is already running and healthy, nothing to do"
    finish unchanged "$target_tag" 0
fi

# 1. Pull first: a missing image or ECR problem fails here, while the old version still serves.
log "pulling ${ECR_REPOSITORY_URL}:${target_tag}"
docker pull --quiet "${ECR_REPOSITORY_URL}:${target_tag}" >/dev/null \
    || die "could not pull ${target_tag} from ECR; nothing was changed, ${current_tag:-no version} keeps running"

# 2. Keep the running container (stopped) under another name, for a fast way back.
#    Port 80 can only be bound once, so this is the short window with no app (single host).
docker rm -f "$OLD_NAME" >/dev/null 2>&1 || true
if container_exists "$CONTAINER_NAME"; then
    docker stop -t 10 "$CONTAINER_NAME" >/dev/null
    docker rename "$CONTAINER_NAME" "$OLD_NAME"
fi

# 3. Start the target and test it.
log "starting $target_tag"
if start_container "$CONTAINER_NAME" "$target_tag" && smoke_test; then
    docker rm -f "$OLD_NAME" >/dev/null 2>&1 || true
    if [[ "$action" == deploy ]]; then
        [[ -n "$current_tag" && "$current_tag" != "$target_tag" ]] && write_state previous_tag "$current_tag"
    else
        # After a rollback the version we left becomes the "previous" one, so a second
        # rollback returns to it (toggle), as an operator would expect.
        write_state previous_tag "$current_tag"
    fi
    write_state current_tag "$target_tag"
    prune_images "$target_tag" "$(read_state previous_tag)"
    log "$action of $target_tag succeeded"
    finish success "$target_tag" 0
fi

# 4. Failure: show why, then restore the old container if there was one.
log "new container failed; last log lines:"
docker logs --tail 30 "$CONTAINER_NAME" 2>&1 | sed 's/^/    /' || true
docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true

if container_exists "$OLD_NAME"; then
    log "restoring ${current_tag:-the previous container}"
    docker rename "$OLD_NAME" "$CONTAINER_NAME"
    docker start "$CONTAINER_NAME" >/dev/null
    if smoke_test; then
        log "rolled back to ${current_tag}; ${target_tag} is NOT deployed"
        finish rolled_back "$current_tag" 1
    fi
    log "the restored container is not healthy either"
    finish failed "${current_tag:-none}" 1
fi

# First deployment: there is nothing to go back to.
log "first deployment failed and there is no previous version to restore"
finish failed none 1
