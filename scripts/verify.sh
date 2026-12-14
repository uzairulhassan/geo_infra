#!/usr/bin/env bash
set -euo pipefail
for file in scripts/*.sh tests/run_all.sh; do bash -n "$file"; done
for file in martin/*.sh postgres/init/*.sh; do sh -n "$file"; done
bash scripts/health.sh --test
python3 -m compileall -q tests
export POSTGRES_PASSWORD=dummy GEOTRAK_DB_PASSWORD=dummy GEOLAYERS_DB_PASSWORD=dummy MARTIN_DB_PASSWORD=dummy
export TILE_AUTH_SHARED_SECRET=dummy GEOLAYERS_TILE_AUTH_SHARED_SECRET=dummy
docker compose config --quiet
docker run --rm --add-host martin:127.0.0.1 \
  -v "$PWD/nginx/templates:/etc/nginx/templates:ro" -v "$PWD/nginx/snippets:/etc/nginx/snippets:ro" \
  -e TILE_AUTH_SHARED_SECRET -e GEOLAYERS_TILE_AUTH_SHARED_SECRET nginx:1.27-alpine nginx -t
