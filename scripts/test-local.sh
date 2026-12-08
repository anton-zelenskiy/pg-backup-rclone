#!/bin/bash
# Integration test: requires Docker and a locally available PostgreSQL image.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

test_dir=$(mktemp -d)
test_name="pg-backup-test-$$"
image="${PG_IMAGE:-postgres:16-alpine}"
cleanup() {
  docker rm -f "$test_name" >/dev/null 2>&1 || true
  docker network rm "$test_name" >/dev/null 2>&1 || true
  rm -rf "$test_dir"
}
trap cleanup EXIT

docker network create "$test_name" >/dev/null
docker run -d --name "$test_name" --network "$test_name" \
  -e POSTGRES_PASSWORD=test-admin "$image" >/dev/null
ready=false
for ((i=0; i<60; i++)); do
  if docker exec "$test_name" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then
    ready=true
    break
  fi
  sleep 1
done
[ "$ready" = true ] || { echo 'Test database did not start' >&2; exit 1; }

docker exec -i "$test_name" psql -X -U postgres -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
CREATE ROLE service_a LOGIN PASSWORD 'password-a';
CREATE ROLE service_b LOGIN PASSWORD 'password-b';
CREATE DATABASE service_a OWNER service_a;
CREATE DATABASE service_b OWNER service_b;
SQL

query() {
  docker exec "$test_name" psql -X -U postgres -d "$1" -Atqc "$2"
}

for service in service_a service_b; do
  query "$service" "SET ROLE $service; CREATE TABLE example (value text); INSERT INTO example VALUES ('$service');"
  cat > "$test_dir/.env.$service" <<EOF
DB_HOST=$test_name
DB_PORT=5432
DB_USER=$service
DB_PASSWORD=password-${service#service_}
DB_NAME=$service
DOCKER_NETWORK=$test_name
PG_IMAGE=$image
BACKUP_DIR=$test_dir/$service
EOF
  make backup ENV_FILE="$test_dir/.env.$service"
  file=$(find "$test_dir/$service" -name '*.sql.gz')
  [ -n "$file" ]
  gzip -t "$file"
  query "$service" 'DROP TABLE example;'
  make restore ENV_FILE="$test_dir/.env.$service" FILE="$file"
  [ "$(query "$service" 'SELECT value FROM example')" = "$service" ]
done

# Command-line overrides select a different existing destination database.
docker exec "$test_name" psql -X -U postgres -v ON_ERROR_STOP=1 \
  -c 'CREATE DATABASE service_copy OWNER service_a' >/dev/null
file=$(find "$test_dir/service_a" -name '*.sql.gz')
make restore ENV_FILE="$test_dir/.env.service_a" DB_NAME=service_copy FILE="$file"
[ "$(query service_copy 'SELECT value FROM example')" = service_a ]

# SQL errors roll back earlier destructive statements in the same restore.
cat > "$test_dir/invalid.sql" <<'SQL'
DROP TABLE example;
SELECT * FROM missing_table;
SQL
if make restore ENV_FILE="$test_dir/.env.service_a" FILE="$test_dir/invalid.sql"; then
  echo 'Restore unexpectedly accepted invalid SQL' >&2; exit 1
fi
[ "$(query service_a 'SELECT value FROM example')" = service_a ]

# Validate gzip before connecting or applying SQL.
printf 'invalid gzip' > "$test_dir/corrupt.sql.gz"
if make restore ENV_FILE="$test_dir/.env.service_a" FILE="$test_dir/corrupt.sql.gz"; then
  echo 'Restore unexpectedly accepted a corrupt archive' >&2; exit 1
fi
if make restore ENV_FILE="$test_dir/.env.service_a" FILE="$test_dir/missing.sql"; then
  echo 'Restore unexpectedly accepted a missing file' >&2; exit 1
fi

# A failed dump must never leave a completed archive or report success.
if make backup ENV_FILE="$test_dir/.env.service_a" \
  BACKUP_DIR="$test_dir/failed" PGDUMP_EXTRA=--invalid-option; then
  echo 'Backup unexpectedly accepted invalid dump flags' >&2; exit 1
fi
[ -z "$(find "$test_dir/failed" -type f)" ]

# A single run can also back up both databases using an administrator connection.
make backup ENV_FILE="$test_dir/.env.service_a" DB_USER=postgres \
  DB_PASSWORD=test-admin BACKUP_ALL_DATABASES=true BACKUP_DIR="$test_dir/all"
for service in service_a service_b service_copy; do
  [ -n "$(find "$test_dir/all" -name "$service.sql.gz")" ]
done
echo 'Local backup/restore integration checks passed.'
