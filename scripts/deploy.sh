#!/usr/bin/env bash
# Production deploy for geo_infra (PostGIS + Martin + Nginx) on the VPS.
# GitHub Actions and SSH fallback both run:
#   cd /path/to/geo_infra && ./scripts/deploy.sh
#
# Set SKIP_GIT_PULL=1 when the caller already updated the working tree
# (the Actions workflow pulls before invoking this script).
#
# Postgres is not force-recreated. Nginx + Martin are, so bind-mounted
# templates/entrypoint always match the pulled tree.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

COMPOSE=(docker compose)

echo "==> Deploying geo_infra from $(pwd)"

if [[ "${SKIP_GIT_PULL:-}" != "1" ]]; then
  echo "==> Fetching origin/main"
  git fetch origin main
  git checkout main
  git pull --ff-only origin main
fi

SHA="$(git rev-parse --short HEAD)"
echo "==> Applying compose at ${SHA}"
"${COMPOSE[@]}" up -d

echo "==> Recreating nginx + martin (reload bind-mounted config)"
"${COMPOSE[@]}" up -d --force-recreate nginx martin

echo "==> Waiting for postgis healthy"
pg_ok=0
for _ in $(seq 1 60); do
  if "${COMPOSE[@]}" exec -T postgis pg_isready -U postgres -d postgres >/dev/null 2>&1; then
    pg_ok=1
    break
  fi
  sleep 2
done
if [[ "$pg_ok" -ne 1 ]]; then
  echo "ERROR: postgis did not become ready" >&2
  "${COMPOSE[@]}" ps || true
  exit 1
fi
"${COMPOSE[@]}" ps

echo "==> Smoke checks (Nginx edge)"
check_port() {
  local port="$1"
  local label="$2"
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:${port}/" || true)"
  if [[ "$code" == "000" || "$code" == "" ]]; then
    echo "ERROR: ${label} (:${port}) did not accept connections" >&2
    return 1
  fi
  echo "    ${label} :${port} -> HTTP ${code}"
}

check_port 8000 "GeoTrak edge"
check_port 8081 "GeoLayers edge"

echo "==> Deployed geo_infra ${SHA} OK"
