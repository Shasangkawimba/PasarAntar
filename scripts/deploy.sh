#!/usr/bin/env bash
# Runs on the VPS, invoked by .github/workflows/release.yml over SSH.
# Pulls the images built by CI, runs migrations, restarts, checks /health,
# and rolls the containers back to the previous release tag on failure.
set -euo pipefail

: "${TAG:?TAG is required}"
: "${APP_IMAGE:?APP_IMAGE is required}"
: "${NGINX_IMAGE:?NGINX_IMAGE is required}"

DEPLOY_PATH="${DEPLOY_PATH:-/opt/PasarAntar}"
PORT="${APP_PORT:-8080}"

cd "$DEPLOY_PATH"
PREV_TAG="$(cat .deployed_tag 2>/dev/null || true)"

compose() {
  APP_IMAGE="$1" NGINX_IMAGE="$2" docker compose "${@:3}"
}

healthy() {
  for _ in $(seq 1 30); do
    if curl -fsS -m 3 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

echo "==> release ${TAG} (previous: ${PREV_TAG:-none})"
git fetch --tags --force origin
git checkout --detach "${TAG}"

echo "==> pulling images"
compose "$APP_IMAGE" "$NGINX_IMAGE" pull app nginx

echo "==> migrating"
# </dev/null: bash reads this script from stdin; without it, `compose run` swallows
# the remaining lines and the deploy exits "successfully" without restarting anything.
compose "$APP_IMAGE" "$NGINX_IMAGE" --profile tools run --rm -T migrate </dev/null

echo "==> starting containers"
compose "$APP_IMAGE" "$NGINX_IMAGE" up -d

if healthy; then
  echo "$TAG" > .deployed_tag
  docker image prune -f >/dev/null 2>&1 || true
  docker builder prune -f >/dev/null 2>&1 || true
  echo "==> ${TAG} is healthy"
  exit 0
fi

echo "==> health check failed for ${TAG}" >&2
compose "$APP_IMAGE" "$NGINX_IMAGE" logs --tail=40 app nginx >&2 || true

if [ -z "$PREV_TAG" ]; then
  echo "no previous release recorded, revert manually (docs/devops/05-cd-rollback.md)" >&2
  exit 1
fi

echo "==> rolling back to ${PREV_TAG}" >&2
git checkout --detach "$PREV_TAG"
compose "${APP_IMAGE%:*}:${PREV_TAG}" "${NGINX_IMAGE%:*}:${PREV_TAG}" up -d
if healthy; then
  echo "==> ${PREV_TAG} restored" >&2
else
  echo "==> rollback health check also failed" >&2
fi
exit 1
