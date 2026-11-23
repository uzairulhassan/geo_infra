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

See [tests/README.md](tests/README.md). On the Docker host:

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

Pushing to `main` does **not** update the VPS. Deploy only when you click the button:

1. Push your changes to `main`.
2. GitHub → **Actions** → **Deploy to production** → **Run workflow**.
3. Wait for the run to go green (SSH → `scripts/deploy.sh` → `docker compose up -d`, recreate Nginx/Martin, smoke-check `:8000` / `:8081`).

Emergency fallback on the VPS (same script Actions uses):

```bash
cd /path/to/geo_infra
./scripts/deploy.sh
```

This workflow updates **shared infra only**. GeoLayers and GeoTrak Maps deploy from their own repos via the same manual **Deploy to production** pattern.

### Required GitHub Actions secrets

Repo **Settings → Secrets and variables → Actions**:

| Secret | Meaning |
| --- | --- |
| `DEPLOY_HOST` | VPS hostname or IP |
| `DEPLOY_USER` | SSH user |
| `DEPLOY_SSH_KEY` | Private key (full PEM) that can SSH as that user |
| `DEPLOY_PATH` | Absolute path to this repo clone on the VPS |
| `DEPLOY_SSH_PORT` | Optional; defaults to `22` if unset |

The VPS clone must be able to `git pull origin main` non-interactively (deploy key or credential helper).

## Operations

* **Firewall:** only **8000** and **8081**. Postgres is loopback-only on
  `127.0.0.1:${POSTGRES_HOST_PORT}` (5434 local, 5432 on the VPS).
* **pgAdmin:** `docker compose --profile tools up -d pgadmin` → `127.0.0.1:5050` (SSH tunnel on VPS).
* **Backups:**  
  `docker compose exec postgis pg_dump -U postgres -Fc <db> > backups/<db>-$(date +%F).dump`  
  for `geotrak`, `riyadh_roads`, `geolayers`. After restore:  
  `docker compose exec postgis bash /scripts/grant-martin-read.sh`
