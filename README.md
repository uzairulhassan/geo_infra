# geo-infra: shared PostGIS, Martin and Nginx

Shared infrastructure for two independent Django projects:

| Project | Repo folder | Public port | Database(s) |
|---|---|---|---|
| GeoTrak Maps | `../naqel-mapserver` | **:8000** | `geotrak`, `riyadh_roads` |
| GeoLayers | `../layeruploading_martintileserver` | **:8081** | `geolayers` |

```
                    ┌──────────────────────────── geo-nginx ───────────────────────────┐
 browser / QGIS ──► │ :8000 /tiles/<src>/z/x/y ─ auth_request ─► geotrak_web /tiles-auth/ │
                    │         └─ 204 ─────────────────────────► martin                  │
                    │       /*  ──────────────────────────────► geotrak_web:8000        │
                    │ :8081 /tiles/geolayers_tile/... ┐                                 │
                    │       /x/<token>/...  (Layer URL)┼ auth_request ► geolayers_web   │
                    │       /m/<token>/...  (Map URL) ┘                                 │
                    │         └─ 204 + X-Tile-Layer ──────────► martin                  │
                    │       /*  ──────────────────────────────► geolayers_web:8000      │
                    └──────────────────────────────────────────────────────────────────┘
                                         geo-martin ──(martin_reader, read-only)──┐
 geotrak_web ──(geotrak_user)──► geo-postgis: geotrak, riyadh_roads ◄─────────────┤
 geolayers_web ─(geolayers_user)► geo-postgis: geolayers ◄────────────────────────┘
```

* **One Postgres instance, three databases, three login roles.** Each app can only
  connect to its own databases. Martin uses `martin_reader` (SELECT / EXECUTE only).
* **One Martin.** Not published on the host. Nginx is the only way in; each port
  exposes only its own sources (`:8081` can never serve `riyadh_roads`).
* **Tile auth via Nginx `auth_request`.** Django answers yes/no; tile bodies go
  Nginx → Martin. GeoTrak uses session / API tokens; GeoLayers uses session / JWT,
  Layer URLs (`/x/<token>/…`), or Map URLs (`/m/<token>/…`).
* **GeoLayers Martin function** `layers_data.geolayers_tile` (migration `layers.0003`)
  serves any `layer_<uuid>` via `?layer=` — no Martin restart on upload.
* Martin tile cache is **off** (`MARTIN_CACHE_MB=0`) so GeoTrak edits are not stale
  (Martin keys tiles by z/x/y and ignores `?v=`). Browsers may cache GeoTrak tiles
  briefly; GeoTrak busts with `?v=<tiles_version>` after network edits.

## First-time setup

```bash
# 1. Shared infra (creates network geo_shared)
cd geo_infra
# Local: use .env   |   VPS: deploy .env.prod contents as .env
docker compose up -d

# 2. Apps (secrets in each app's .env must match geo_infra/.env)
cd ../naqel-mapserver && docker compose -f docker-compose.prod.yml up -d --build
cd ../layeruploading_martintileserver && docker compose -f docker-compose.prod.yml up -d --build

# 3. After GeoLayers' FIRST migrate (creates geolayers_tile):
cd ../geo_infra && docker compose restart martin
```

Local development (bind-mount source) uses `docker-compose.yml` in each app instead of
`docker-compose.prod.yml`.

### Secret alignment

| geo-infra `.env` | GeoTrak `.env` | GeoLayers `.env` |
|---|---|---|
| `GEOTRAK_DB_PASSWORD` | `DB_PASSWORD`, `RIYADH_ROADS_DB_PASSWORD` | – |
| `GEOLAYERS_DB_PASSWORD` | – | password inside `DATABASE_URL` |
| `TILE_AUTH_SHARED_SECRET` | `TILE_AUTH_SHARED_SECRET` | – |
| `GEOLAYERS_TILE_AUTH_SHARED_SECRET` | – | `TILE_AUTH_SHARED_SECRET` |

Environment files (gitignored; no `.env.example`):
* **`.env`** — local development
* **`.env.prod`** — production source of truth; deploy its contents as `.env` on the VPS

## GeoTrak tile tokens

```bash
docker compose -f ../naqel-mapserver/docker-compose.prod.yml exec geotrak_maps \
  python manage.py tile_tokens create --name "QGIS – Ops" --layers riyadh_roads --days 90
```

Clients send the token as `?token=`, `Authorization: Bearer gtk_…`, or `X-Tile-Token`.

To require auth on roads tiles (disable anonymous):

```bash
python manage.py tile_tokens set-layer riyadh_roads --no-anonymous
```

## Tests

See the testing instructions below. On the Docker host:

```bash
bash tests/run_all.sh [--load]
```

## Verify

```bash
curl -si http://localhost:8000/tiles/riyadh_roads/10/690/430 | head -1
curl -si http://localhost:8000/tiles/catalog | head -1                        # 404
curl -si http://localhost:8081/tiles/riyadh_roads/10/690/430 | head -1         # 404
curl -si "http://localhost:8081/tiles/geolayers_tile/0/0/0?layer=layer_<hex>" | head -1
curl -si "http://localhost:8081/x/<token>/0/0/0.pbf" | head -1              # Layer URL tile
curl -si "http://localhost:8081/m/<token>/layer_<hex>/0/0/0.pbf" | head -1  # Map URL tile
```

## Production deploy (GitHub Actions)

Use **Actions → Deploy to production → Run workflow** on `main` after pushing. Pushes alone never deploy.
The runner verifies the release first. The VPS serializes deployments with `flock`, checks for local edits, and rejects a stale workflow SHA.
The SSH host key is pinned under the alias `geo-production`. Verify a replacement key independently before changing the pin.
Keep all three deployments on the same VPS with access to the same lock file in `/var/lock`.

The runner validates Nginx with dummy secrets. The VPS waits for PostGIS and Martin, reloads both application routes, and verifies both sites twice. A failed upgrade attempts to restore the previous Git revision. Run this workflow for updates to an existing stack with both applications installed.

An HTTP error fails readiness. GeoTrak must serve the homepage and login, while GeoLayers must redirect to its own login page and serve it successfully. Review the Actions log for the revision and probe results.

### Required GitHub Actions secrets

Repo **Settings → Secrets and variables → Actions**:

| Secret | Meaning |
| --- | --- |
| `DEPLOY_HOST` | VPS hostname or IP |
| `DEPLOY_USER` | SSH user |
| `DEPLOY_SSH_KEY` | Private key (full PEM) that can SSH as that user |
| `DEPLOY_PATH` | Absolute path to this repo clone on the VPS |
| `DEPLOY_SSH_PORT` | Optional; defaults to `22` if unset |

The VPS clone must be able to `git fetch origin main` non-interactively (deploy key or credential helper).

## Operations

* **Firewall:** only **8000** and **8081**. Postgres is loopback-only on
  `127.0.0.1:${POSTGRES_HOST_PORT}` (5434 local, 5432 on the VPS).
* **pgAdmin:** `docker compose --profile tools up -d pgadmin` → `127.0.0.1:5050` (SSH tunnel on VPS).
* **Backups:**  
  `docker compose exec postgis pg_dump -U postgres -Fc <db> > backups/<db>-$(date +%F).dump`  
  for `geotrak`, `riyadh_roads`, `geolayers`. After restore:  
  `docker compose exec postgis bash /scripts/grant-martin-read.sh`

## Tests: unit, end-to-end, latency, and load

| Layer | What | Where | Runs on |
|---|---|---|---|
| Unit / integration | Django logic: tokens, sessions, Layer/Map URLs, permissions, usage counting, management commands, the PostGIS tile function | `naqel-mapserver/tile_access/tests.py`, `layeruploading_martintileserver/apps/layers/tests.py`, `…/apps/maps/tests.py` | Django test runner (PostGIS test DB) |
| Config | `nginx -t`, migrations match models | `run_all.sh` | containers |
| End-to-end smoke | Real HTTP through Nginx → Django auth → Martin: status codes, headers, CORS, revocation, isolation between ports | `smoke_test.py` | any machine with Python 3 (stdlib only) |
| Latency | Per-request time split into **auth** (Django), **martin** (render) and **network/Nginx** | `latency_probe.py` | your PC (real browser numbers) or the server |
| Load | Throughput and percentiles under concurrency, with direct-Martin baselines | `load/tiles.js` (k6) | `grafana/k6` container |

### One command (on the Docker host)

```bash
cd geo_infra
bash tests/run_all.sh            # config + unit + smoke + latency
bash tests/run_all.sh --load     # ... + k6 load test (RATE=20/s per scenario for 1m)
RATE=60 DURATION=3m bash tests/run_all.sh --only load
```

`run_all.sh` creates throwaway fixtures (a `loadtest` GeoTrak editor and token, plus
a GeoLayers user with a 5,000-point layer and a Layer URL) and **always removes
them at the end**. The fixtures' secrets live only in `tests/.fixtures.json`
(mode 600, gitignored, deleted on exit). Reports go to `tests/reports/`.

Unit tests create their test databases with the `postgres` superuser (from
`geo-infra/.env`), so the app roles don't need `CREATEDB`.

### Measuring "browser → auth → Martin → browser"

Every tile response from Nginx carries the server-side split:

```
X-Timing-Auth:   0.004   # Django auth_request subrequest (seconds)
X-Timing-Martin: 0.012   # Time until Nginx receives Martin response headers (seconds)
```

**In the browser:** open DevTools → Network, filter on `tiles` (GeoTrak) or
`geolayers_tile` / `/x/` / `/m/` (GeoLayers), and click a tile:
* **Timing** tab → *Waiting for server response* (TTFB) = auth + martin + Nginx + one network round trip.
* **Headers** tab → `X-Timing-Auth` / `X-Timing-Martin` show the server-side part.
* Network round trip ≈ TTFB − auth − martin.

**From your PC (scripted, same numbers a browser sees):**

```bash
## on the server: create fixtures and copy them to your PC (delete afterwards!)
docker compose -f ../naqel-mapserver/docker-compose.prod.yml exec -T geotrak_maps python manage.py tile_loadtest_fixture
docker compose -f ../layeruploading_martintileserver/docker-compose.prod.yml exec -T web python manage.py tile_loadtest_fixture
##   -> put both JSON outputs into tests/.fixtures.json as {"geotrak": ..., "geolayers": ...}

python3 tests/latency_probe.py --fixtures tests/.fixtures.json \
    --geotrak http://<server>:8000 --geolayers http://<server>:8081 --keep-alive -n 200
```

Sample output layout (your numbers will differ):

```
scenario                           ok/err             total            ttfb         connect            auth          martin        network+
GeoTrak  | API token                200/0     p50 /  p95      ...
GeoTrak  | session (web map)        200/0     ...
GeoLayers| session (builder)        200/0     ...
GeoLayers| Layer URL                200/0     ...
Martin   | riyadh (no auth)         200/0     (server-side run only, via --martin)
```

The cost of authentication = **auth** column, or (Nginx row − Martin-direct row)
from the server-side run. Expect auth to be a few milliseconds: one indexed token
or session lookup plus one usage upsert, on the same host. Martin time depends on
zoom and data density. From a remote PC, **network round-trip time usually
dominates**. Measure, don't assume.

### Load test details (k6)

Scenarios (each at `RATE` tiles/s, constant-arrival-rate):

| scenario | path |
|---|---|
| `geotrak_token` | `:8000/tiles/riyadh_roads/...` + `Authorization: Bearer gtk_…` |
| `geotrak_session` | same, with the GeoTrak session cookie (web map) |
| `geolayers_session` | `:8081/tiles/geolayers_tile/...?layer=` + GeoLayers session cookie |
| `geolayers_share` | `:8081/x/<token>/...pbf` (Layer URL) |
| `martin_riyadh`, `martin_geolayers` | Martin directly, **no auth**: the baseline |

The pass/fail thresholds are p95 < `P95_MS` (default 500 ms) per scenario and < 1 % errors.
The summary also shows `tile_auth_ms` and `tile_martin_ms` per scenario.

To find capacity, raise `RATE` until a threshold fails. The usual first bottleneck
is the Django auth workers (`GUNICORN_WORKERS`, typically 2 for each app on a 4GB VPS),
because every tile makes one auth call. Then it's Martin/PostGIS at high zoom on dense data.
