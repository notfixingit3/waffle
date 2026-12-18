# Deployment Guide

## Quick Start (Local Development)

```bash
docker compose up --build
```

- Application: http://localhost:8383
- Admin password: `syrup` (change with `ADMIN_PASSWORD` env var)

---

## Production Deployment

### Environment Variables

Create a `.env` file in the project root:

```bash
# Required
JWT_SECRET=your-super-secret-jwt-key-min-32-chars
ADMIN_PASSWORD=your-secure-admin-password
APP_HOST=yourdomain.com          # used in share message URLs

# Optional (defaults shown)
DATABASE_URL=postgres://user:pass@host:5432/syrup?sslmode=require
PORT=8383
GIN_MODE=release
COOKIE_SECURE=true
TRUSTED_PROXIES=                 # comma-separated CIDRs; defaults to RFC1918
```

### Option 1: Docker Compose (Single Server)

```bash
# Production build
docker compose -f docker-compose.yml up -d --build

# View logs
docker compose logs -f

# Update to a new release — migrations run automatically on startup
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
```

### Option 2: Railway

1. Connect your GitHub repo to Railway
2. Add PostgreSQL plugin
3. Set environment variables in Railway dashboard
4. Deploy

Railway will auto-detect the `Dockerfile` in each service directory.

### Option 3: Render

1. Create a new Web Service
   - Build command: `docker compose up --build`
   - Start command: (handled by Docker)

2. Create a PostgreSQL database
4. Set `DATABASE_URL` and other env vars

### Option 4: Fly.io

```bash
# Install flyctl
curl -L https://fly.io/install.sh | sh

# Application (uses root Dockerfile)
fly launch --dockerfile Dockerfile --name syrup-app

# Database
fly postgres create --name syrup-db
```

---

## Instagram In-App Browser Notes

The app is optimized for Instagram's in-app browser (WebKit on iOS, Chrome Custom Tabs on Android):

- Viewport locked to prevent zoom
- Touch targets minimum 44x44px
- No pull-to-refresh conflicts
- Fast tap response (no 300ms delay)

Test by sharing your waffle link in an Instagram DM and opening it.

---

## SSL / HTTPS

Required for production. The app uses WebSockets which require HTTPS in most browsers.

**Recommended:** Put Cloudflare or nginx in front for SSL termination.

Example nginx config:

```nginx
server {
    listen 443 ssl http2;
    server_name yourdomain.com;
    
    location / {
        proxy_pass http://localhost:8383;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
    }
    
    location /ws/ {
        proxy_pass http://localhost:8383;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
```

---

## Database Migrations

Migrations run automatically on backend startup. To run manually:

```bash
docker compose exec backend ./main migrate
```

---

## PostgreSQL 16 -> 19 Upgrade

The compose files now use `postgres:19-alpine` and mount a **new** volume, `postgres_data_19`, at `/var/lib/postgresql` (PostgreSQL 18+ images store data in `/var/lib/postgresql/<major>/docker` and refuse to start with a volume at `/var/lib/postgresql/data`). The old PG16 `postgres_data` volume is no longer mounted but is left **untouched** for rollback.

> **Never reuse a PG16 data directory in place.** Major versions are not file-compatible; PG19 will not start on it. Upgrade via dump/restore into the fresh volume. Stay on the `-alpine` image so the musl `en_US.utf8` locale matches the existing database.

If you pull this change and just run `docker compose up`, you get an **empty** PG19 database (the app would re-run migrations on empty data). Follow these steps **before** starting the new stack. Every step is safe to repeat. Commands use `docker compose`; for production add `-f docker-compose.prod.yml` and your env file, and find the real volume name with `docker volume ls | grep postgres_data` (it is prefixed with the compose project name).

### 1. Back up and verify (old PG16 stack still running)

```bash
mkdir -p backups
./scripts/pg-upgrade-check.sh > backups/before.txt        # row counts, indexes, collation, migration version
docker compose exec -T postgres pg_dump -U syrup -Fc syrup > backups/syrup-pg16.dump
ls -l backups/syrup-pg16.dump                              # must be non-empty
docker compose exec -T postgres pg_restore --list < backups/syrup-pg16.dump | head   # must list objects without error
./scripts/backup.sh                                        # extra plain-SQL gzip copy
```

> `scripts/restore.sh` only supports `.sql` / `.sql.gz`, not `-Fc` custom dumps. Use `pg_restore` as shown below for `.dump` files.

### 2. Test-restore into a scratch PG19 container (no published port)

```bash
docker run -d --name pgscratch -e POSTGRES_USER=syrup -e POSTGRES_PASSWORD=scratch -e POSTGRES_DB=syrup postgres:19-alpine
until docker exec pgscratch pg_isready -U syrup -d syrup; do sleep 1; done
docker exec -i pgscratch pg_restore -U syrup -d syrup --no-owner --exit-on-error < backups/syrup-pg16.dump
DB_CONTAINER=pgscratch ./scripts/pg-upgrade-check.sh > backups/after-scratch.txt
diff backups/before.txt backups/after-scratch.txt          # only server_version should differ
# The scratch container initializes an empty `syrup` database, so a plain restore has nothing to conflict with.
# If you re-run into the same scratch container, add --clean --if-exists to the pg_restore command.
docker rm -f pgscratch
```

### 3. Switch to PG19

```bash
docker compose stop app postgres        # old volume postgres_data is now idle; do NOT delete it
git pull                                # compose now points at postgres_data_19 + postgres:19-alpine
docker compose up -d postgres           # postgres ONLY, never `up -d` without a service name here
docker compose exec -T postgres pg_isready -U syrup -d syrup
```

**Bind-mount deployments** (e.g. `./postgres_data:/var/lib/postgresql/data`): with postgres stopped, run `mv ./postgres_data ./postgres_data_pg16_bak` (renaming a directory inside the project directory needs no sudo), then change the mount to a new empty `./postgres_data_19:/var/lib/postgresql`. Keep `./postgres_data_pg16_bak` untouched for rollback.

> **Live compose files may differ from the repo** (bind mounts, extra labels/networks). Edit the live compose file **in place** (image tag and volume mount only) instead of copying the repo's compose file over it. Pull only the new database image with `docker pull postgres:19-alpine`, not a blanket `docker compose pull`.

### 4. Restore and verify

```bash
docker compose exec -T postgres pg_restore -U syrup -d syrup --no-owner --exit-on-error < backups/syrup-pg16.dump
./scripts/pg-upgrade-check.sh > backups/after.txt
diff backups/before.txt backups/after.txt                  # only server_version should differ
docker compose up -d app
curl -fsS http://localhost:8383/health
```

> **Do not start the app before the restore finishes.** On an empty database the app runs its migrations and creates tables, and the restore then fails with "already exists" errors. If that happened (the new volume was initialized and migrated), reset only the new volume as described below, then restore again. As a lighter alternative on a database that only holds migration-created tables, add `--clean --if-exists` to `pg_restore`, which drops and recreates each dumped object (tested to be re-runnable).

Check in `after.txt`: row counts match, 31 indexes, `datcollate`/`datctype` = `en_US.utf8`, `schema_migrations` version unchanged with `dirty = f`.

If the restore fails partway, the target is no longer empty. Reset only the **new** volume and retry: `docker compose stop postgres && docker compose rm -f postgres && docker volume rm <project>_postgres_data_19`, then redo step 3 onward.

### Rollback

```bash
docker compose down                                        # stops app + postgres (no -v!)
git checkout <previous-commit> -- docker-compose.yml docker-compose.prod.yml   # back to postgres:16-alpine + postgres_data
docker compose up -d                                       # PG16 starts on the untouched old volume
```

Once PG19 has been stable for a while, remove the old volume manually (`docker volume rm <project>_postgres_data`) and the unused `postgres_data:` declaration.

---

## Backup

Use the included scripts (requires `.env` in the project root):

```bash
# Backup — writes a gzipped dump to ./backups/
./scripts/backup.sh

# Restore — restores from a specific backup file
./scripts/restore.sh backups/syrup-backup-YYYYMMDD-HHMMSS.sql.gz
```

Or manually:

```bash
# Backup
docker compose exec postgres pg_dump -U syrup syrup | gzip > backup.sql.gz

# Restore
gunzip -c backup.sql.gz | docker compose exec -T postgres psql -U syrup syrup
```

> **Note:** Never commit backup files to git. The `backups/` directory is in `.gitignore`.

---

## Progressive Web App (PWA)

- **HTTPS Required**: Service workers require HTTPS in production. Local development works over HTTP because `localhost` is a secure context.
- **Offline Support**: Public pages (home, waffle list, waffle detail, buyer stats) are cached for offline viewing via a service worker.
- **Admin Isolation**: Admin dashboard routes (`/admin/*`) are excluded from the service worker and offline cache.
- **Cache Invalidation**: When deploying a new version, the service worker cache is automatically invalidated. Returning users will see an "Update Available" toast prompting them to reload.

---

## Monitoring

Health check endpoint: `GET /health`

Returns:
```json
{"status": "ok", "db": "connected"}
```

Set up UptimeRobot or similar to ping `/health` every 5 minutes.
