# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build & Development Commands

```bash
# Initial setup
corepack enable
yarn
yarn build:public      # Build design system packages first
yarn build             # Build all packages

# This runs the full monorepo build with topological ordering (dependencies first).
# If you ever run into the same issue again where @speckle/shared has a partial build, you can fix it by building it first:

yarn workspace @speckle/shared build
yarn build

# Or to build just frontend-2 specifically:

yarn workspace @speckle/frontend-2 build
# The warnings about node:async_hooks and node:inspector will still appear during the frontend-2 build, but they're harmless - the build will complete successfully.

# Development
yarn dev               # Run all packages in dev mode
yarn dev:minimal       # Server + frontend-2 only (most common)
yarn dev:server        # Server only
yarn dev:frontend-2    # Frontend only
yarn dev:docker:up     # Start PostgreSQL, Redis, MinIO, Maildev containers
yarn dev:docker:down   # Stop containers

# Code quality
yarn prettier:check    # Check formatting
yarn prettier:fix      # Fix formatting
yarn cz                # Commitizen for semantic commits

# GraphQL codegen
yarn gqlgen            # Generate types for server and frontend
```

### Server-specific (packages/server)

```bash
yarn test                        # Run tests
yarn test --grep="@auth"         # Filter by test tag
yarn test:coverage               # With coverage
yarn lint                        # ESLint + TypeScript check
yarn cli db migrate              # Run database migrations
yarn cli bull monitor            # Queue monitoring UI
```

### Frontend-specific (packages/frontend-2)

```bash
yarn workspace @speckle/frontend-2 dev
yarn workspace @speckle/frontend-2 build
yarn workspace @speckle/frontend-2 gqlgen
```

## Architecture Overview

### Monorepo Structure

- **Yarn 4.5.0 workspaces** with Node.js 22.17.1
- Workspace packages use `workspace:^` references

### Main Packages

| Package                   | Description              | Tech Stack                                         |
| ------------------------- | ------------------------ | -------------------------------------------------- |
| `@speckle/server`         | GraphQL API backend      | Express, Apollo Server v4, PostgreSQL, Redis, Knex |
| `@speckle/frontend-2`     | Web application          | Nuxt 3, Vue 3 Composition API, Tailwind CSS        |
| `@speckle/viewer`         | 3D visualization library | Three.js, Rollup (published to npm)                |
| `@speckle/shared`         | Isomorphic utilities     | TypeScript, Tshy (ESM + CommonJS)                  |
| `@speckle/ui-components`  | Vue component library    | Vue 3, Storybook, Tailwind                         |
| `@speckle/tailwind-theme` | Design system            | Tailwind preset + plugin                           |

### Service Packages

- `preview-service`: Headless preview generation
- `webhook-service`: External webhook delivery
- `fileimport-service`: File parsing (Python + Node.js)

### Server Module Architecture

Server uses a module-based architecture in `/packages/server/modules/`:

- Each module has `index.ts` with `init()` and `finalize()` functions
- GraphQL schemas in `graph/schemas/`, resolvers in `graph/resolvers/`
- Key modules: auth, core, workspaces, automate, comments, dashboards

### Feature Flags

Environment variables with `FF_` prefix (e.g., `FF_WORKSPACES_MODULE_ENABLED`)

#### Auto Collaborator (`FF_AUTO_COLLABORATOR_ENABLED`)

When enabled, automatically grants `stream:contributor` access so that:
- **New users** are added to all existing projects on signup
- **New projects** have all existing users added as contributors (the project owner keeps `stream:owner`)

This removes the need to manually run `scripts/bulk-add-collaborators-db.sh` after each SSO signup. Enable by adding `FF_AUTO_COLLABORATOR_ENABLED=true` to `.env` and restarting the server.

Implementation: `packages/server/modules/core/events/autoCollaborator.ts`, registered in `packages/server/modules/core/index.ts`.

##### Auto Owner (`AUTO_OWNER_EMAIL`)

Optional companion setting, read only when `FF_AUTO_COLLABORATOR_ENABLED` is on. Set it to the email of one account that should hold `stream:owner` on **every** project:

```bash
AUTO_OWNER_EMAIL=d.veld@whitbywood.com
```

- **New project** → the account is granted `stream:owner`, upserted *after* the contributor sweep so it overrides the `stream:contributor` row that sweep inserts.
- **That account is (re-)created** → it is granted `stream:owner` on all existing projects, so an SSO re-provision does not silently demote it to contributor.

The account is resolved by email (case-insensitive) inside the SQL statement, so an unset value, a typo, or a deleted account is a logged no-op rather than a startup failure. Leaving it unset preserves the previous contributor-only behaviour exactly. This does not remove the project creator's own `stream:owner` — projects simply end up with two owners.

The listeners only fire on creation events, so after setting this for the first time run the one-time backfill for projects that already exist:

```bash
./scripts/backfill-auto-owner.sh
```

## Key Development Patterns

### TypeScript

- **Strict mode** everywhere - avoid `any` without justification
- **Type guards over assertions** - use narrowing instead of `as` casting
- **Explicit return types** for exported functions
- **Object parameters** over positional parameters for functions with multiple args

### Server: Factory Pattern for DI

```typescript
const getUserByIdFactory = (deps: { db: Knex }) => (params: { userId: string }) => {
  return deps.db.from('Users').where('userId', params.userId).first()
}
const getUserById = getUserByIdFactory({ db })
```

### Frontend: Vue 3 Composition API

- **No Vuex/Pinia** - use composables and provide/inject
- **Script setup organization**: types → props/emits → composables → refs → computed → functions → watch → lifecycle
- **Logging**: use `useLogger()`, `useSafeLogger()`, `devLog()` - never `console.log`
- **Icons**: Lucide icons only (`lucide-vue-next`) - Heroicons deprecated

### GraphQL Fragment-Based Architecture

```typescript
// Components define their data requirements via fragments
graphql(`
  fragment UserCard_User on User {
    id
    name
    email
  }
`)
// Fragment naming: {ComponentName}_{GraphQLType}
// Always include `id` field for Apollo cache
```

### Import Order

1. Node modules
2. Workspace packages (`@speckle/...`)
3. Local aliases (`~/lib/...` for frontend, `@/modules/...` for server)
4. Never use relative imports beyond same directory

### Styling (Frontend)

- Use semantic color classes from `@speckle/tailwind-theme`
- Reference `packages/tailwind-theme/src/plugin.ts` for CSS variables
- Reference `packages/tailwind-theme/src/preset.ts` for Tailwind config

## Testing

### Server Tests (Mocha + Chai)

- Tests use `@tag` naming convention (e.g., `@auth`, `@core-streams`)
- Run specific tags: `yarn test --grep="@auth"`
- Test DB setup: `yarn cli:test db migrate`

### Frontend/Shared Tests (Vitest)

```bash
yarn workspace @speckle/shared test
yarn workspace @speckle/ui-components test
```

## Git Workflow

- **Semantic commits** required - use `yarn cz` for interactive commit
- **Squash merges** to main - PR title becomes commit message
- **PR title format**: `type(scope): description` (e.g., `feat(frontend-2): add settings panel`)
- Pre-commit hooks enforce ESLint, TypeScript, and Prettier

## External Services (Docker)

| Service    | Purpose        | Ports                  |
| ---------- | -------------- | ---------------------- |
| PostgreSQL | Database       | 5432                   |
| Redis      | Cache/sessions | 6379                   |
| MinIO      | S3 storage (production runs the [Silo](https://github.com/pgsty/silo) fork, `pgsty/silo`; upstream MinIO is archived and its images are gone from Docker Hub) | 9001 (UI), 9000 (API)  |
| Maildev    | Email testing  | 1080 (UI), 1025 (SMTP) |
| Prometheus | Metrics store  | 9090                   |
| Grafana    | Dashboards     | 3100                   |

## Docker Deployment

### Prerequisites
- Docker Engine 28.2+ with Docker Compose v2

### Start Services
```bash
# Start dependencies (postgres, redis, minio)
docker compose -f docker-compose-deps.yml up -d

# Build images and start services (all build steps happen inside Docker)
# IMPORTANT: Always set SPECKLE_SERVER_VERSION or the UI will show "custom"
SPECKLE_SERVER_VERSION=2.29.0 docker compose -f docker-compose-speckle.yml up -d --build
```

Check the latest version at https://github.com/specklesystems/speckle-server/releases/latest

### Upgrade Procedure

This deployment uses a fork of the upstream Speckle repository. To upgrade to a new version:

**Step 1: Sync the fork on GitHub**
- Go to https://github.com/vivid-orange/speckle-server
- Click "Sync fork" to pull the latest upstream changes

**Step 2: Pull and merge updates**
```bash
cd /home/speckle-user/git/speckle-server
git fetch origin
git merge origin/main --no-edit
```

If there are merge conflicts, resolve them manually (typically in custom files like `docker-compose-speckle.yml` or nginx configs).

**Step 3: Run database migrations (if needed)**

Some upgrades require database migrations. Run them inside the container:
```bash
docker compose -f docker-compose-speckle.yml exec speckle-server yarn cli db migrate
```

**Step 4: Rebuild and deploy**
```bash
SPECKLE_SERVER_VERSION=2.29.0 docker compose -f docker-compose-speckle.yml up -d --build
```

Replace the version with the target version from https://github.com/specklesystems/speckle-server/releases/latest. The `--build` flag is required to rebuild images with the new code.

**Step 5: Verify the upgrade**
1. Check version in UI at https://speckle.whitbywood.com
2. Test web authentication (login/logout)
3. Test connector authentication from Revit/Rhino
4. Check logs: `docker compose -f docker-compose-speckle.yml logs speckle-server --tail=50`

**Rollback procedure**

If issues occur after upgrade:
```bash
# Stop services
docker compose -f docker-compose-speckle.yml down

# Find the previous commit
git log --oneline -10

# Revert to previous version
git reset --hard <previous-commit-hash>

# Rebuild with old version
SPECKLE_SERVER_VERSION=X.Y.Z docker compose -f docker-compose-speckle.yml up -d --build
```

### Key Configuration (docker-compose-speckle.yml)
All URL settings must use the same protocol (http or https) and match your actual server URL:

| Variable | Service | Purpose |
|----------|---------|---------|
| `CANONICAL_URL` | speckle-server | Server URL for API |
| `FRONTEND_ORIGIN` | speckle-server | Redirect URL after auth |
| `NUXT_PUBLIC_API_ORIGIN` | frontend-2 | API URL for browser |
| `NUXT_PUBLIC_BASE_URL` | frontend-2 | Base URL for frontend |
| `DOMAIN_ALIAS` | speckle-ingress | Alias domain that 301-redirects to primary `DOMAIN` |

### Object Size Limits
If you encounter "Object too large" errors when uploading large models, adjust these environment variables:

| Variable | Service | Default | Purpose |
|----------|---------|---------|---------|
| `MAX_OBJECT_SIZE_MB` | speckle-server | 100 | Maximum size for individual database objects |
| `MAX_REQUEST_BODY_SIZE_MB` | speckle-server | 100 | Maximum HTTP request body size |
| `FILE_SIZE_LIMIT_MB` | speckle-server, speckle-ingress | 100 | Maximum file upload size (also controls nginx `client_max_body_size`) |

After changing these values, rebuild the affected services:
```bash
docker compose -f docker-compose-speckle.yml up -d --build speckle-server speckle-ingress
```

### Reset Database
```bash
docker compose -f docker-compose-speckle.yml down
docker compose -f docker-compose-deps.yml down -v  # -v removes volumes
docker compose -f docker-compose-deps.yml up -d
docker compose -f docker-compose-speckle.yml up -d
```

### Domain Alias (Redirect)

To make an additional domain redirect (301) to the primary domain:

1. Point the alias domain's DNS A record to the same server IP
2. Add `DOMAIN_ALIAS=<alias-domain>` to `.env`
3. Run the init-letsencrypt script (or manually obtain a cert for the alias):
   ```bash
   ./utils/docker-compose-ingress/init-letsencrypt.sh
   ```
4. Rebuild ingress: `docker compose -f docker-compose-speckle.yml up -d --build speckle-ingress`

All requests to the alias domain will 301-redirect to the primary domain. OAuth, cookies, and CORS stay on the primary domain.

### HTTPS with Let's Encrypt

The deployment uses Let's Encrypt for SSL certificates with automatic renewal.

**Initial Setup (first time only):**
```bash
chmod +x utils/docker-compose-ingress/init-letsencrypt.sh
./utils/docker-compose-ingress/init-letsencrypt.sh
```

**Certificate Renewal:**
- Certbot container checks for renewal every 12 hours automatically
- Renewals use **webroot** authentication: nginx serves the ACME challenge from `/var/www/certbot` (shared volume) on port 80, so certbot does not need to bind port 80 itself. The renewal config in `/etc/letsencrypt/renewal/<domain>.conf` must have `authenticator = webroot` — this is set by `init-letsencrypt.sh` step 6
- After renewal, reload nginx to use the new certificate:
  ```bash
  docker compose -f docker-compose-speckle.yml exec speckle-ingress nginx -s reload
  ```

**Troubleshooting renewal failures:**

If `docker compose -f docker-compose-speckle.yml logs certbot` shows `404` errors fetching `/.well-known/acme-challenge/...`, the renewal config is likely set to standalone instead of webroot (certbot tries to bind port 80, nginx already has it, so Let's Encrypt hits nginx's 404). Verify:
```bash
docker compose -f docker-compose-speckle.yml exec certbot \
  grep authenticator /etc/letsencrypt/renewal/*.conf
# Should print: authenticator = webroot
```
Fix by re-issuing via webroot (this updates the renewal config in place):
```bash
docker compose -f docker-compose-speckle.yml exec certbot certbot certonly \
  --webroot --webroot-path /var/www/certbot --non-interactive --agree-tos \
  --email t.reinhardt@whitbywood.com -d speckle.whitbywood.com
docker compose -f docker-compose-speckle.yml exec speckle-ingress nginx -s reload
```

**Check Certificate Status:**
```bash
docker compose -f docker-compose-speckle.yml run --rm certbot certificates
```

**Verify HTTPS:**
```bash
curl -I https://speckle.whitbywood.com
curl -I http://speckle.magmaworks.co.uk  # Should 301-redirect to https://speckle.whitbywood.com
```

**Related Files:**
- `utils/docker-compose-ingress/init-letsencrypt.sh` - Certificate initialization script
- `utils/docker-compose-ingress/nginx/templates/nginx.conf.template` - Nginx SSL config

**SSL Configuration:**
The nginx config includes the following security settings:
- TLS 1.2 and 1.3 only (older protocols disabled)
- SSL session caching (10MB shared cache, 1 day timeout)
- Session tickets disabled for forward secrecy

**Security Headers:**
| Header | Value | Purpose |
|--------|-------|---------|
| `Strict-Transport-Security` | `max-age=31536000; includeSubDomains` | Forces HTTPS for 1 year |
| `X-Content-Type-Options` | `nosniff` | Prevents MIME-sniffing |
| `X-Frame-Options` | `SAMEORIGIN` | Prevents clickjacking |

### Email Configuration

Configure SMTP in `.env`:
```bash
EMAIL_ENABLED=true
EMAIL_HOST=pro2.mail.ovh.net      # Your SMTP server
EMAIL_PORT=587
EMAIL_FROM=noreply@example.com
EMAIL_USERNAME=noreply@example.com
EMAIL_PASSWORD=your-password
EMAIL_SECURE=false                 # true for port 465 (implicit TLS)
EMAIL_REQUIRE_TLS=true             # true for port 587 (STARTTLS)
```

Test SMTP credentials:
```bash
curl -v --url "smtp://your-smtp-server:587" \
  --user "user@example.com:password" \
  --mail-from "user@example.com" \
  --mail-rcpt "test@example.com" \
  -T /dev/null --ssl-reqd
```

### Azure AD / Microsoft Entra ID Authentication

Configure SSO with Microsoft Entra ID by adding these variables to `.env`:

```bash
STRATEGY_AZURE_AD=true
AZURE_AD_ORG_NAME=Microsoft Entra ID
AZURE_AD_IDENTITY_METADATA=https://login.microsoftonline.com/<TENANT_ID>/v2.0/.well-known/openid-configuration
AZURE_AD_CLIENT_ID=<your-client-id>
AZURE_AD_ISSUER=https://login.microsoftonline.com/<TENANT_ID>/v2.0
AZURE_AD_CLIENT_SECRET=<your-client-secret>
```

**Azure Portal Requirements:**
1. Register an application in Azure Portal → App registrations
2. Set Redirect URI to `https://your-domain/auth/azure/callback` (Web platform)
3. Enable **ID tokens** under Authentication → Implicit grant
4. Add optional claim: **email** under Token configuration
5. Grant API permissions: `openid`, `profile`, `email`, `User.Read`
   - `User.Read` is required for syncing company name and profile photo from Microsoft Graph

**Troubleshooting:**
- "Invalid state" errors: Have users clear cookies or use incognito mode
- Callback URL must exactly match (no trailing slash differences)

### Bulk User Management Scripts

Scripts in `scripts/` for managing user access to projects:

| Script | Purpose | Requirements |
|--------|---------|--------------|
| `bulk-invite.sh` | Invite users by email to all projects | API token with `streams:read`, `streams:write`, `profile:read`, `users:invite` |
| `bulk-add-users.sh` | Invite registered users by userId | Same as above |
| `bulk-add-collaborators-db.sh` | Direct DB insert (no invite acceptance needed) | PostgreSQL access |

**Enable `users:invite` scope** (disabled by default):
1. Add `FF_USERS_INVITE_SCOPE_IS_PUBLIC=true` to `.env`
2. Restart speckle-server

**Usage:**
```bash
# Via API (users must accept invites)
SPECKLE_TOKEN=your-token ./scripts/bulk-add-users.sh

# Direct database (immediate access, no acceptance)
./scripts/bulk-add-collaborators-db.sh
```

## Monitoring (Prometheus + Grafana)

Prometheus scrapes the speckle-server `/metrics` endpoint every 15s. Grafana provides a pre-built "Speckle Server Overview" dashboard.

```bash
# Start monitoring
docker compose -f docker-compose-deps.yml up -d prometheus grafana
```

**Accessing from your local machine (SSH tunnel):**

Grafana and Prometheus are bound to `127.0.0.1` on the server, so you need an SSH tunnel to access them remotely:

```bash
ssh -i ~/.ssh/assets-speckle_key.pem -L 3100:localhost:3100 -L 9090:localhost:9090 speckle-user@speckle.whitbywood.com
```

Keep the terminal open, then in your browser:
- **Grafana:** http://localhost:3100 (credentials in `.env`: `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD`)
- **Prometheus:** http://localhost:9090

**Dashboard panels:** Knex connection pool (free/used/pending/remaining), connection acquisition duration, DB query errors, HTTP request rate & duration, HTTP error rate, active connections, WebSocket clients, subscription operations, Node.js heap memory, CPU usage, resident memory, preview job queue, file import job queue.

**Config files:**
- `setup/prometheus/prometheus.yml` — scrape config
- `setup/grafana/provisioning/datasources/prometheus.yml` — auto-provisioned datasource
- `setup/grafana/provisioning/dashboards/dashboards.yml` — dashboard provisioning
- `setup/grafana/dashboards/speckle-overview.json` — pre-built dashboard

Data is persisted in `prometheus-data` and `grafana-data` Docker volumes (30-day retention for Prometheus).

## Scheduled Maintenance

### Docker Image Cleanup (cron)

A weekly cron job runs as `speckle-user` to prune dangling Docker images (old build layers from `--build` rebuilds):

```
0 3 * * 0 docker image prune -f >> /var/log/docker-prune.log 2>&1
```

- Runs every Sunday at 3am
- Only removes **dangling** (untagged) images — running containers are never affected
- Output logged to `/var/log/docker-prune.log` (file must be owned by `speckle-user`; if it is missing, cron cannot create it in `/var/log` and the job silently never runs)
- View/edit with `crontab -e` (as `speckle-user`)

A second weekly job clears Docker build cache older than a week, which otherwise grows by gigabytes with every rebuild:

```
15 3 * * 0 docker builder prune -f --filter until=168h >> /var/log/docker-prune.log 2>&1
```

**Never remove the MinIO images** (`minio/minio:latest` / `minio/minio:RELEASE.2025-09-07T16-13-09Z`) or the `minio-data-pre-silo-2026-12-07` volume until Silo is confirmed stable: together they are the only rollback from the Silo switch, and `minio/minio` can no longer be pulled.

### Monthly Image Refresh (cron)

`scripts/refresh-images.sh` keeps the base images under the locally built Speckle images (server, frontend-2, preview, webhook, IFC import, ingress) current. It runs on the first Sunday of each month at 3:30am:

```
30 3 1-7 * * [ "$(date +\%u)" = 7 ] && /home/speckle-user/git/speckle-server/scripts/refresh-images.sh >> /var/log/speckle-refresh-images.log 2>&1
```

- The Dockerfiles pin base images by digest, so a plain `--build` rebuild changes nothing; the script looks up the current digest of each pinned tag (e.g. `node:22-bookworm-slim`, `nginx:1.30-trixie`) and updates the `FROM` lines
- Tags the running images `:rollback`, rebuilds with the running `SPECKLE_SERVER_VERSION`, recreates the services, and health-checks the site (container health, a 1-minute crash-loop soak, GraphQL API and home page via the public domain)
- On failure it restores the `:rollback` images and reverts the Dockerfiles; on success it commits and pushes the new pins to `origin/devops`
- Emails `t.reinhardt@whitbywood.com` the result either way
- Refuses to run if local `devops` differs from `origin/devops`, the Dockerfiles have uncommitted edits, or less than 10GB is free, so it never deploys unpushed code
- Base images only: it does not pick up new Speckle releases or npm dependency updates (see Upgrade Procedure)
- Run by hand any time: `./scripts/refresh-images.sh`
- Manual rollback after a run: `docker tag speckle/<image>:rollback speckle/<image>:local` for each image, then `docker compose -f docker-compose-speckle.yml up -d --no-deps --force-recreate`

**Important:** Do not use `docker system prune --volumes` — it can delete PostgreSQL/MinIO data if those containers are stopped.

### Disk Space Alerts (cron)

`scripts/check-disk.sh` checks root filesystem usage every hour and emails an alert when it exceeds 80%:

```
0 * * * * /home/speckle-user/git/speckle-server/scripts/check-disk.sh >> /var/log/check-disk.log 2>&1
```

- Sends to `t.reinhardt@whitbywood.com` via the server's SMTP config (OVH)
- Includes filesystem and Docker disk usage in the alert
- Output logged to `/var/log/check-disk.log` (file must be owned by `speckle-user`)
- Threshold can be changed by editing `THRESHOLD=80` in the script
- Uses `--login-options "AUTH=LOGIN"` for curl SMTP — OVH advertises GSSAPI first, which fails without Kerberos

### Nightly Backups (cron)

`scripts/backup.sh` backs up Postgres and MinIO every night at 2:30am:

```
30 2 * * * /home/speckle-user/git/speckle-server/scripts/backup.sh >> /var/log/speckle-backup.log 2>&1
```

- Each run writes `/home/speckle-user/backups/<YYYY-MM-DD_HHMM>/` containing `globals.sql.zst` (roles), `speckle.dump` (`pg_dump -Fc -Z zstd`, ~1GB) and `minio/` (copy of the MinIO volume)
- MinIO snapshots use `rsync --link-dest`, so unchanged files are hard-linked and each snapshot only costs new uploads
- Keeps the 3 newest snapshots plus the 2 newest Sunday ones (`KEEP_DAILY` / `KEEP_WEEKLY`); about 6–7GB in steady state
- Integrity: each dump is checked with `pg_restore --list` before the snapshot is finalized; a failure removes the partial snapshot and emails `t.reinhardt@whitbywood.com`
- Takes ~3 minutes; uses `sudo` for reading the MinIO volume and pruning (snapshot `minio/` dirs are root-owned)
- **Off-site:** if `scripts/backup-offsite.sh` exists and is executable, it is called with the snapshot path after each successful run. Until it exists, backups live only on this server's disk.

Restore:
```bash
# Database (into an empty database; stop speckle-server first)
zstd -dc <snapshot>/globals.sql.zst | docker compose -f docker-compose-deps.yml exec -T postgres sh -c 'psql -U "$POSTGRES_USER" -d postgres'
docker compose -f docker-compose-deps.yml exec -T postgres sh -c 'pg_restore -U "$POSTGRES_USER" -d speckle --clean --if-exists' < <snapshot>/speckle.dump

# MinIO (stop minio first)
sudo rsync -a --delete <snapshot>/minio/ "$(docker volume inspect -f '{{.Mountpoint}}' speckle-server_minio-data)/"
```

### Nginx Reload for Cert Renewal (cron)

A daily cron job reloads nginx so it picks up renewed Let's Encrypt certificates:

```
0 4 * * * docker compose -f /home/speckle-user/git/speckle-server/docker-compose-speckle.yml exec -T speckle-ingress nginx -s reload >> /var/log/nginx-reload.log 2>&1
```

- Runs every day at 4am (after certbot's 12-hour renewal cycle has had time to act)
- Nginx reload is graceful — no dropped connections, no downtime
- Reloads unconditionally; this is cheap and avoids needing to inspect cert mtimes
- Output logged to `/var/log/nginx-reload.log` (file must be owned by `speckle-user`)
- View/edit with `crontab -e` (as `speckle-user`)

Without this, renewed certs sit on disk but nginx keeps serving the old (in-memory) cert until the next manual reload or container restart.

### Docker Log Rotation

Container logs are capped by `/etc/docker/daemon.json`:

```json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "50m",
    "max-file": "3"
  }
}
```

- Each container keeps at most **3 log files of 50MB each** (150MB max per container)
- Applies only to containers created **after** the config was added — existing containers must be recreated (`docker compose ... up -d --force-recreate`)
- If logs grow unexpectedly, check which container is the culprit:
  ```bash
  sudo find /var/lib/docker/containers -name "*.log" -exec ls -lhS {} + | head -5
  ```
- To truncate a log without restarting the container:
  ```bash
  sudo truncate -s 0 /var/lib/docker/containers/<container-id>/<container-id>-json.log
  ```

## IDE Setup (VSCode)

1. Open using `workspace.code-workspace` file
2. Install **Volar** extension (not Vetur)
3. **Disable** built-in "TypeScript and JavaScript Language Features" for Volar's Take Over Mode
