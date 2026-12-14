#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
previous=${1:?Previous deployment revision required}
revision=$(git rev-parse HEAD)
echo "Deploying infrastructure $revision"

health=$(cat scripts/health.sh)
apply() {
  docker compose config --quiet &&
    docker compose run --rm --no-deps nginx nginx -t &&
    docker compose up -d --wait --wait-timeout 120 postgis &&
    docker compose up -d --no-deps --force-recreate --wait --wait-timeout 120 martin &&
    docker compose up -d --no-deps --force-recreate nginx &&
    docker compose exec -T nginx nginx -t &&
    bash -c "$health"
}

if apply; then
  echo "Deployed $revision"
  exit 0
fi

if [[ "$previous" != "$revision" ]]; then
  echo "Restoring previous infrastructure configuration" >&2
  git switch --detach "$previous"
  apply
  echo "Previous configuration restored"
fi
exit 1
