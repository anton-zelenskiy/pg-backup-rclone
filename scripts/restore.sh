#!/bin/bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib/postgres.sh"

require_var PGDATABASE
require_var RESTORE_FILE
if [ ! -f "$RESTORE_FILE" ] || [ ! -r "$RESTORE_FILE" ]; then
  log "ERROR: restore file is not readable: ${RESTORE_FILE}"
  exit 1
fi

case "$RESTORE_FILE" in
  *.sql.gz) gzip -t -- "$RESTORE_FILE" ;;
  *.sql) ;;
  *) log 'ERROR: expected a .sql.gz or .sql backup'; exit 1 ;;
esac

log "Restoring ${RESTORE_FILE} into ${PGUSER}@${PGHOST}:${PGPORT}/${PGDATABASE}"
psql_args=(-X -w -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE"
  --set ON_ERROR_STOP=on --single-transaction)
if [[ "$RESTORE_FILE" = *.gz ]]; then
  gzip -dc -- "$RESTORE_FILE" | psql "${psql_args[@]}"
else
  psql "${psql_args[@]}" --file "$RESTORE_FILE"
fi
log "Restore completed: ${PGDATABASE}"
