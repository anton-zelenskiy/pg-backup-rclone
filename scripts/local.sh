#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
action="${1:-}"
case "$action" in
  backup|restore) ;;
  *) echo 'Usage: local.sh backup|restore' >&2; exit 1 ;;
esac

# Exported variables (including make DB_PORT=...) override the selected file.
settings=(DB_HOST DB_PORT DB_USER DB_PASSWORD DB_NAME PGHOST PGPORT PGUSER
  PGPASSWORD PGDATABASE BACKUP_DIR BACKUP_KEEP_DAYS BACKUP_ALL_DATABASES
  PGDUMP_EXTRA DOCKER_NETWORK PG_IMAGE FILE)
override_names=()
override_values=()
for name in "${settings[@]}"; do
  if [[ -v "$name" ]]; then
    override_names+=("$name")
    override_values+=("${!name}")
  fi
done

ENV_FILE="${ENV_FILE-.env.local}"
if [ -n "$ENV_FILE" ]; then
  if [ ! -f "$ENV_FILE" ]; then
    echo "Missing configuration: $ENV_FILE (copy .env.local.example or use ENV_FILE= for environment-only configuration)" >&2
    exit 1
  fi
  set -a
  source "$ENV_FILE"
  set +a
fi
for i in "${!override_names[@]}"; do
  export "${override_names[$i]}=${override_values[$i]}"
done

export DB_HOST="${DB_HOST:-${PGHOST:-127.0.0.1}}"
export BACKUP_KEEP_DAYS="${BACKUP_KEEP_DAYS:-0}"
export UPLOAD_ENABLED=false
profile="$(basename "${ENV_FILE:-environment}")"
profile="${profile#.env.}"
backup_dir="${BACKUP_DIR:-./backups/$profile}"

# Keep bind-mounted files owned by the invoking host user, even on daemons
# configured with userns-remap.
args=(run --rm --network "${DOCKER_NETWORK:-host}" --userns host --user "$(id -u):$(id -g)"
  --mount "type=bind,src=$PWD/scripts,dst=/scripts,readonly"
  --entrypoint bash)
for name in "${settings[@]}" UPLOAD_ENABLED; do
  case "$name" in BACKUP_DIR|DOCKER_NETWORK|PG_IMAGE|FILE) continue ;; esac
  if [[ -v "$name" ]]; then
    export "$name"
    args+=(--env "$name")
  fi
done

if [ "$action" = backup ]; then
  mkdir -p "$backup_dir"
  backup_dir="$(cd "$backup_dir" && pwd)"
  echo "Local backup directory: $backup_dir"
  args+=(--mount "type=bind,src=$backup_dir,dst=/backups" --env BACKUP_DIR=/backups)
else
  if [ -z "${FILE:-}" ] || [ ! -f "$FILE" ]; then
    echo 'Restore requires FILE=/path/to/database.sql.gz (or .sql)' >&2
    exit 1
  fi
  restore_dir="$(cd "$(dirname "$FILE")" && pwd)"
  args+=(--mount "type=bind,src=$restore_dir,dst=/restore,readonly"
    --env "RESTORE_FILE=/restore/$(basename "$FILE")")
fi

exec docker "${args[@]}" "${PG_IMAGE:-postgres:16-alpine}" "/scripts/$action.sh"
