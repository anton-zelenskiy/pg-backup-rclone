# pg-backup-rclone

Local and scheduled **PostgreSQL** backups, with optional upload to Google Drive (via [rclone](https://rclone.org/)). Use the Make commands for local backup/restore, or add a `db-backup` service to a Docker Compose stack.

## Documentation

- [Google Cloud + rclone setup](docs/google-cloud-rclone-setup.md) — OAuth, Drive API, `rclone config`, Docker mount
- [Publish to Docker Hub](docs/docker-hub.md) — build, tag, push, use published image

## Features

- In-container scheduling with [supercronic](https://github.com/aptible/supercronic) (`BACKUP_CRON`)
- Upload to Google Drive or any rclone remote
- Local volume retention (`BACKUP_KEEP_DAYS`)
- Remote retention (`RCLONE_KEEP_DAYS`) — old timestamp folders only; `latest/` is kept
- Backup all databases on an instance (`BACKUP_ALL_DATABASES=true`)
- One-shot mode for manual runs (`RUN_ONCE=true`)
- Local backup and restore with separate connection files for multiple services
- Compressed plain SQL dumps restored with `psql`

## Local backup and restore

Requires Bash, Make, and Docker; PostgreSQL clients run in the official PostgreSQL
image, so no local PostgreSQL or rclone installation/configuration is needed.
Run these commands from this repository:

```bash
cp .env.local.example .env.local
# Edit .env.local with your database's host, published port, and credentials.
make backup
make restore FILE=backups/local/20261208_120000/my_database.sql.gz
```

`make backup` always disables uploads. Files are stored on your machine under
`backups/<connection-file-name>/<timestamp>/<database>.sql.gz`; `.env.local`
uses `backups/local/`. Manual backups are kept indefinitely by default
(`BACKUP_KEEP_DAYS=0`). Set `BACKUP_DIR` in a connection file to choose another
directory. Backups and credential files are gitignored.

The target database must already exist and the restore user must have permission
to create/drop its objects. **Restore replaces objects included in the dump**
(the default dump flags include `--clean --if-exists`). Restore uses a single
transaction and stops on the first SQL error, rolling back SQL changes on failure.
Both `.sql.gz` and plain `.sql` files are supported; select a file explicitly with
`FILE`. The destination comes from the chosen credentials, so a backup can also
be restored into a different database. Restore one database at a time, even when
the backup run used `BACKUP_ALL_DATABASES=true`.

### Multiple local services

Keep one trusted Bash configuration file per connection (quote passwords with
single quotes). For example:

```bash
cp .env.local.example .env.service-a
cp .env.local.example .env.service-b
# Edit each file: DB_HOST, DB_PORT, DB_USER, DB_PASSWORD, DB_NAME.
# For example, service-a on port 5433 and service-b on port 5438.
make backup ENV_FILE=.env.service-a
make backup ENV_FILE=.env.service-b
make restore ENV_FILE=.env.service-b FILE=backups/service-b/20261208_120000/my_database.sql.gz
```

Each connection gets its own directory, including when both services use the
same database name. Exported variables and Make command-line variables override
the selected file:

```bash
make backup ENV_FILE=.env.service-a DB_PORT=5434
make restore ENV_FILE=.env.service-a DB_NAME=my_database_copy FILE=/path/to/my_database.sql.gz
# Or skip the connection file and use environment variables entirely:
DB_HOST=127.0.0.1 DB_PORT=5433 DB_USER=app DB_PASSWORD='secret' DB_NAME=app \
  make backup ENV_FILE=
```

`DB_*` settings take precedence over their `PG*` aliases. Prefer credential files
to passwords typed into shell history. Configuration files are sourced as Bash;
use only files you trust. Use `.env.local.example` for these commands; `.env.example`
remains the scheduled sidecar configuration.

The default `DOCKER_NETWORK=host` connects to published ports on Linux. On Docker
Desktop, enable host networking, or set `DOCKER_NETWORK=bridge` and
`DB_HOST=host.docker.internal`. For databases without published ports, use the
database's Docker network name as `DOCKER_NETWORK` and container/service name as
`DB_HOST` (with the internal port, usually 5432).
`PG_IMAGE=postgres:16-alpine` selects the client version; change it to match your
server's major version when needed (for example, `postgres:17-alpine`).

## Quick start

1. Complete [Google Cloud + rclone setup](docs/google-cloud-rclone-setup.md) on the server.
2. Add the `db-backup` service (see below).
3. Run:

```bash
docker compose --profile backup up -d
docker compose run --rm -e RUN_ONCE=true -e SCHEDULE_ENABLED=false db-backup
docker compose logs -f db-backup
```

## Docker Compose

```yaml
services:
  db-backup:
    image: YOUR_USER/pg-backup-rclone:latest   # or build: ../pg-backup-rclone
    profiles: ["backup"]
    restart: unless-stopped
    env_file: [.env]
    environment:
      DB_HOST: db
      DB_PORT: "5432"
      DB_USER: ${POSTGRES_USER}
      DB_PASSWORD: ${POSTGRES_PASSWORD}
      DB_NAME: ${POSTGRES_DB}
      BACKUP_ALL_DATABASES: "true"
      BACKUP_CRON: "0 3 * * 0"
      RCLONE_REMOTE: gdrive
      RCLONE_PATH: backups/my-project
      RCLONE_CONFIG_SOURCE: /config/rclone/rclone.conf
      BACKUP_KEEP_DAYS: "7"
      RCLONE_KEEP_DAYS: "30"
    volumes:
      - ${RCLONE_CONFIG_DIR:-/home/aztech/.config/rclone}:/config/rclone:ro
      - db_backup_data:/backups
    networks: [app-network]
    depends_on: [db]

volumes:
  db_backup_data:
```

See [docker-compose.example.yml](docker-compose.example.yml) and [.env.example](.env.example).

### Commands

```bash
docker compose --profile backup up -d
docker compose logs -f db-backup
docker compose run --rm -e RUN_ONCE=true -e SCHEDULE_ENABLED=false db-backup
docker compose run --rm -e RUN_ONCE=true -e SCHEDULE_ENABLED=false -e UPLOAD_ENABLED=false db-backup
```

## Environment variables

| Variable | Default | Description |
|----------|---------|-------------|
| `DB_HOST` / `PGHOST` | `db` | PostgreSQL host |
| `DB_PORT` / `PGPORT` | `5432` | PostgreSQL port |
| `DB_USER` / `PGUSER` | — | PostgreSQL user |
| `DB_PASSWORD` / `PGPASSWORD` | — | PostgreSQL password |
| `DB_NAME` / `PGDATABASE` | — | Single database (when `BACKUP_ALL_DATABASES=false`) |
| `BACKUP_ALL_DATABASES` | `false` | Dump every user database on the server |
| `PGDUMP_EXTRA` | `--clean --if-exists --no-owner --no-acl` | Extra `pg_dump` flags |
| `BACKUP_CRON` | `0 3 * * 0` | Cron schedule (weekly Sunday 03:00 UTC) |
| `SCHEDULE_ENABLED` | `true` | `false` = run once and exit |
| `RUN_ONCE` | `false` | Force one-shot backup |
| `BACKUP_ON_START` | `false` | Run backup when container starts |
| `BACKUP_DIR` | `/backups` | Local backup directory |
| `BACKUP_KEEP_DAYS` | `7` | Delete local run folders older than N days |
| `UPLOAD_ENABLED` | `true` | Set `false` for local-only |
| `RCLONE_CONFIG_SOURCE` | `/config/rclone/rclone.conf` | Mounted read-only config on host |
| `RCLONE_REMOTE` | `gdrive` | rclone remote name (from `rclone listremotes`) |
| `RCLONE_PATH` | `Backups/default` | Folder under Drive, e.g. `backups/market-crm` |
| `RCLONE_KEEP_DAYS` | `30` | Remove remote timestamp folders older than N days |
| `RCLONE_DRIVE_ROOT_FOLDER_ID` | — | Optional Shared drive / folder root ID |
| `RCLONE_CONFIG_DIR` | — | Host path mounted to `/config/rclone` (compose only) |

## Backup layout & restore

```
gdrive:backups/market-crm/
  20260517_090800/
    market_crm.sql.gz
  latest/
    market_crm.sql.gz
```

```bash
gunzip -c market_crm.sql.gz | docker compose exec -T db psql -U market_crm -d market_crm
```

The image also includes `/scripts/restore.sh`. With a backup directory mounted
at `/backups`, invoke it directly to bypass scheduling:

```bash
docker compose run --rm --entrypoint bash \
  -e RESTORE_FILE=/backups/20260517_090800/market_crm.sql.gz \
  db-backup /scripts/restore.sh
```

Set `DB_NAME` to the intended destination database for restore.

## Build (local)

```bash
docker build -t pg-backup-rclone:local .
```

To publish: [docs/docker-hub.md](docs/docker-hub.md)

## Verify local commands

```bash
bash scripts/test-local.sh
```

This integration test creates a temporary PostgreSQL container and Docker network,
checks separate credentials, backups and restores, destination overrides, SQL
rollback, invalid archives, and failed dumps, then removes its test resources.
It uses `PG_IMAGE` when set; otherwise it uses `postgres:16-alpine`.

## Troubleshooting

Logs: `docker compose logs db-backup`

| Symptom | Fix |
|---------|-----|
| Google Drive / rclone issues | [docs/google-cloud-rclone-setup.md](docs/google-cloud-rclone-setup.md) |
| `rclone config not found` | Set `RCLONE_CONFIG_DIR` to host `~/.config/rclone` |
| Mount error / `not a directory` | Mount directory `~/.config/rclone`, not a missing file path |
| PostgreSQL connection failed | `DB_HOST=db`, same network, password matches `db` service |
| `directory not empty` on retention | Update image — retention skips `latest/` |

## License

MIT
