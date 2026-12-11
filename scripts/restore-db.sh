#!/usr/bin/env bash
# Restore drill: replay a dump into a scratch database and count tables.
# Run it after every backup you care about; an untested dump is a guess.
# Usage: ./scripts/restore-db.sh backups/pasarantar-YYYYmmdd-HHMMSS.sql.gz
set -euo pipefail

DEPLOY_PATH="${DEPLOY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"
FILE="${1:?usage: $0 <backup.sql.gz>}"
TARGET="${RESTORE_DB:-pasarantar_restore_test}"

cd "$DEPLOY_PATH"
[ -f "$FILE" ] || { echo "no such file: $FILE" >&2; exit 1; }

PROD_DB="$(docker compose exec -T postgres sh -c 'echo "$POSTGRES_DB"' | tr -d '\r')"
if [ "$TARGET" = "$PROD_DB" ] && [ "${RESTORE_INTO_PROD:-no}" != "yes" ]; then
  echo "refusing to restore into the production database ($TARGET); set RESTORE_INTO_PROD=yes" >&2
  exit 1
fi

echo "==> recreating $TARGET"
docker compose exec -T postgres \
  sh -c 'psql -U "$POSTGRES_USER" -d postgres -v ON_ERROR_STOP=1 -q' 2>/dev/null <<SQL
DROP DATABASE IF EXISTS $TARGET;
CREATE DATABASE $TARGET;
SQL

echo "==> replaying $FILE"
gunzip -c "$FILE" | docker compose exec -T postgres \
  sh -c "psql -U \"\$POSTGRES_USER\" -d $TARGET -v ON_ERROR_STOP=1 -q -o /dev/null"

TABLES="$(docker compose exec -T postgres \
  sh -c "psql -U \"\$POSTGRES_USER\" -d $TARGET -tAc \"select count(*) from information_schema.tables where table_schema='public'\"")"

echo "restore ok: $TABLES tables in $TARGET"
