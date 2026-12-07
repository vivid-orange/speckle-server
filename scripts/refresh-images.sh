#!/bin/bash
set -euo pipefail
# refresh-images.sh - Monthly refresh of the base images under the locally built Speckle images
# Usage: Add to crontab to run on the first Sunday of each month:
#   30 3 1-7 * * [ "$(date +\%u)" = 7 ] && /home/speckle-user/git/speckle-server/scripts/refresh-images.sh >> /var/log/speckle-refresh-images.log 2>&1
#
# The Dockerfiles pin every base image by digest, so a plain rebuild changes nothing. Each run:
#   1. resolves the current digest of every pinned base image tag and updates the FROM lines
#   2. tags the running images as :rollback, then rebuilds and recreates the Speckle services
#   3. health-checks the site; on failure restores the :rollback images and reverts the Dockerfiles
#   4. on success commits and pushes the new pins
# and emails the result either way.

BRANCH="${BRANCH:-devops}"
MIN_FREE_GB="${MIN_FREE_GB:-10}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-300}"  # seconds to wait for speckle-server to report healthy
RECIPIENT="t.reinhardt@whitbywood.com"
HOST_NAME=$(hostname)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${REPO_DIR}/.env"
COMPOSE=(docker compose -p speckle-server -f "${REPO_DIR}/docker-compose-speckle.yml")
SERVICES=(speckle-server speckle-frontend-2 preview-service webhook-service ifc-import-server speckle-ingress)
DOCKERFILES=(
  packages/server/Dockerfile
  packages/frontend-2/Dockerfile
  packages/preview-service/Dockerfile
  packages/webhook-service/Dockerfile
  packages/ifc-import-service/Dockerfile
  utils/docker-compose-ingress/Dockerfile
)

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') - $*"; }

send_alert() {
  local subject="$1" body="$2"
  local smtp_host smtp_port smtp_user smtp_pass smtp_from
  smtp_host=$(grep '^EMAIL_HOST=' "$ENV_FILE" | cut -d'=' -f2- || true)
  smtp_port=$(grep '^EMAIL_PORT=' "$ENV_FILE" | cut -d'=' -f2- || true)
  smtp_user=$(grep '^EMAIL_USERNAME=' "$ENV_FILE" | cut -d'=' -f2- || true)
  smtp_pass=$(grep '^EMAIL_PASSWORD=' "$ENV_FILE" | cut -d'=' -f2- || true)
  smtp_from=$(grep '^EMAIL_FROM=' "$ENV_FILE" | cut -d'=' -f2- || true)
  if [ -z "$smtp_host" ] || [ -z "$smtp_user" ] || [ -z "$smtp_pass" ] || [ -z "$smtp_from" ]; then
    log "ERROR: Missing SMTP configuration in ${ENV_FILE}, cannot send alert"
    return
  fi

  # netrc file keeps credentials out of the process list
  local netrc
  netrc=$(mktemp)
  chmod 600 "$netrc"
  printf 'machine %s login %s password %s\n' "$smtp_host" "$smtp_user" "$smtp_pass" > "$netrc"
  printf 'From: %s\nTo: %s\nSubject: %s\nContent-Type: text/plain; charset=UTF-8\n\n%s\n\n--\nSent by refresh-images.sh on %s\n' \
    "$smtp_from" "$RECIPIENT" "$subject" "$body" "$HOST_NAME" |
    curl -s --url "smtp://${smtp_host}:${smtp_port}" --ssl-reqd --login-options "AUTH=LOGIN" \
      --netrc-file "$netrc" --mail-from "$smtp_from" --mail-rcpt "$RECIPIENT" --upload-file - ||
    log "ERROR: Failed to send alert email"
  rm -f "$netrc"
}

PINS_TOUCHED=""

# Abort before anything was deployed: undo any pin edits and report why
abort() {
  log "ABORTED: $1"
  if [ -n "$PINS_TOUCHED" ]; then
    git checkout -- "${DOCKERFILES[@]}"
  fi
  send_alert "Image refresh skipped: ${HOST_NAME}" "The monthly Speckle image refresh did not run: $1
Nothing was changed. See /var/log/speckle-refresh-images.log on ${HOST_NAME}."
  exit 1
}

container() { echo "speckle-server-$1-1"; }

# repository part of a service's image name, e.g. speckle/speckle-server
image_repo() {
  local image
  image=$(docker inspect -f '{{.Config.Image}}' "$(container "$1")")
  echo "${image%:*}"
}

# Site is healthy when every service runs, speckle-server reports healthy, the API answers through
# the ingress, and nothing restarts during a one-minute soak
health_check() {
  local domain svc waited=0 restarts_before restarts_after
  domain=$(grep '^DOMAIN=' "$ENV_FILE" | cut -d'=' -f2- | tr -d "'\"")

  until [ "$(docker inspect -f '{{.State.Health.Status}}' "$(container speckle-server)" 2>/dev/null)" = healthy ]; do
    if [ "$waited" -ge "$HEALTH_TIMEOUT" ]; then
      HEALTH_ERROR="speckle-server not healthy after ${HEALTH_TIMEOUT}s"
      return 1
    fi
    sleep 10
    waited=$((waited + 10))
  done

  restarts_before=$(for svc in "${SERVICES[@]}"; do docker inspect -f '{{.RestartCount}}' "$(container "$svc")"; done)
  sleep 60
  for svc in "${SERVICES[@]}"; do
    if [ "$(docker inspect -f '{{.State.Running}}' "$(container "$svc")" 2>/dev/null)" != true ]; then
      HEALTH_ERROR="${svc} is not running"
      return 1
    fi
  done
  restarts_after=$(for svc in "${SERVICES[@]}"; do docker inspect -f '{{.RestartCount}}' "$(container "$svc")"; done)
  if [ "$restarts_before" != "$restarts_after" ]; then
    HEALTH_ERROR="a container restarted during the health check (crash loop?)"
    return 1
  fi

  if ! curl -sf --max-time 30 "https://${domain}/graphql" -H 'content-type: application/json' \
      -d '{"query":"{serverInfo{version}}"}' | grep -q '"version"'; then
    HEALTH_ERROR="GraphQL API at https://${domain}/graphql did not answer"
    return 1
  fi
  if [ "$(curl -sL -o /dev/null -w '%{http_code}' --max-time 30 "https://${domain}/")" != 200 ]; then
    HEALTH_ERROR="home page at https://${domain}/ did not return 200"
    return 1
  fi
}

on_error() {
  local exit_code=$? line=$1
  log "ERROR: refresh failed at line ${line} (exit ${exit_code})"
  send_alert "Image refresh FAILED: ${HOST_NAME}" "The Speckle image refresh failed unexpectedly at line ${line} (exit ${exit_code}).
Check that the site is up, and see /var/log/speckle-refresh-images.log on ${HOST_NAME}.
If the services were already recreated, the previous images are tagged :rollback (e.g. speckle/speckle-server:rollback)."
  exit "$exit_code"
}
trap 'on_error $LINENO' ERR

cd "$REPO_DIR"

# Only one refresh at a time
exec 9> /tmp/speckle-refresh-images.lock
flock -n 9 || { log "Another refresh is running, exiting"; exit 1; }

log "Starting image refresh"

# Preconditions: deploy only what is already on GitHub, and never mix in local Dockerfile edits
[ "$(git rev-parse --abbrev-ref HEAD)" = "$BRANCH" ] || abort "the checkout is on $(git rev-parse --abbrev-ref HEAD), not ${BRANCH}"
git fetch -q origin "$BRANCH" || abort "git fetch from origin failed"
[ "$(git rev-parse HEAD)" = "$(git rev-parse "origin/${BRANCH}")" ] ||
  abort "local ${BRANCH} and origin/${BRANCH} differ; push or pull them first"
git diff --quiet HEAD -- "${DOCKERFILES[@]}" || abort "the Dockerfiles have uncommitted changes"
FREE_GB=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
[ "$FREE_GB" -ge "$MIN_FREE_GB" ] || abort "only ${FREE_GB}G free on /, need ${MIN_FREE_GB}G"

# Rebuild with the version the running server reports, or the UI shows "custom"
SPECKLE_SERVER_VERSION=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$(container speckle-server)" |
  sed -n 's/^SPECKLE_SERVER_VERSION=//p')
case "$SPECKLE_SERVER_VERSION" in
  "" | custom) abort "could not read SPECKLE_SERVER_VERSION from the running speckle-server" ;;
esac
export SPECKLE_SERVER_VERSION

# 1. Update base image digests
CHANGES=""
PINS_TOUCHED=1
while read -r ref; do
  tag="${ref%@*}"
  old="${ref#*@}"
  new=$(docker buildx imagetools inspect "$tag" --format '{{json .Manifest}}' | jq -r .digest) ||
    abort "could not look up the current digest of ${tag}"
  if [ "$new" != "$old" ]; then
    sed -i "s#${tag}@${old}#${tag}@${new}#g" "${DOCKERFILES[@]}"
    CHANGES+="  ${tag}: ${old:7:12} -> ${new:7:12}"$'\n'
  fi
done < <(grep -ohE '^FROM( --platform=[^ ]+)? [^ ]+@sha256:[0-9a-f]{64}' "${DOCKERFILES[@]}" | awk '{print $NF}' | sort -u)

if [ -z "$CHANGES" ]; then
  log "All base images are current, nothing to do"
  send_alert "Image refresh: no updates on ${HOST_NAME}" "All base images of the Speckle images are already current. Nothing was rebuilt."
  exit 0
fi
log "Base image updates:"$'\n'"$CHANGES"

# 2. Keep the running images as :rollback, then rebuild and recreate
for svc in "${SERVICES[@]}"; do
  docker tag "$(docker inspect -f '{{.Image}}' "$(container "$svc")")" "$(image_repo "$svc"):rollback"
done

restore_images() {
  for svc in "${SERVICES[@]}"; do
    docker tag "$(image_repo "$svc"):rollback" "$(image_repo "$svc"):local"
  done
}

if ! "${COMPOSE[@]}" build "${SERVICES[@]}"; then
  log "ERROR: build failed, restoring images and Dockerfiles"
  restore_images
  git checkout -- "${DOCKERFILES[@]}"
  send_alert "Image refresh FAILED (build): ${HOST_NAME}" "Rebuilding the Speckle images with these base image updates failed:
${CHANGES}
Nothing was deployed; the running services are unchanged and the Dockerfiles were reverted.
See /var/log/speckle-refresh-images.log on ${HOST_NAME}."
  exit 1
fi

# 3. Deploy and verify, or roll back
HEALTH_ERROR="docker compose up failed"
if ! { "${COMPOSE[@]}" up -d --no-deps "${SERVICES[@]}" && health_check; }; then
  log "ERROR: health check failed (${HEALTH_ERROR}), rolling back"
  FIRST_ERROR="$HEALTH_ERROR"
  restore_images
  git checkout -- "${DOCKERFILES[@]}"
  "${COMPOSE[@]}" up -d --no-deps --force-recreate "${SERVICES[@]}"
  if health_check; then
    ROLLBACK_RESULT="The previous images were restored and the site is healthy again."
  else
    ROLLBACK_RESULT="The previous images were restored, but the site is STILL UNHEALTHY (${HEALTH_ERROR}). Check it now."
  fi
  log "$ROLLBACK_RESULT"
  send_alert "Image refresh FAILED, rolled back: ${HOST_NAME}" "After rebuilding the Speckle images with these base image updates:
${CHANGES}
the health check failed: ${FIRST_ERROR}

${ROLLBACK_RESULT}
The Dockerfiles were reverted. See /var/log/speckle-refresh-images.log on ${HOST_NAME}."
  exit 1
fi

# 4. Record the new pins
NGINX_VERSION=$(docker exec "$(container speckle-ingress)" nginx -v 2>&1 | sed 's#.*/##')
git add -- "${DOCKERFILES[@]}"
git commit -q -m "chore(deps): refresh base image digests" -m "Automated monthly refresh by scripts/refresh-images.sh:"$'\n'"${CHANGES}"
PUSH_RESULT="The new pins were committed and pushed to origin/${BRANCH}."
git push -q origin "$BRANCH" || PUSH_RESULT="The new pins were committed, but pushing to origin/${BRANCH} FAILED; push it by hand."
log "Refresh complete. ${PUSH_RESULT}"

send_alert "Image refresh OK: ${HOST_NAME}" "The Speckle images were rebuilt on updated base images and the site passed its health check.

Base image updates:
${CHANGES}
Ingress nginx: ${NGINX_VERSION}
${PUSH_RESULT}

If something looks wrong, the previous images are tagged :rollback (e.g. speckle/speckle-server:rollback)."
