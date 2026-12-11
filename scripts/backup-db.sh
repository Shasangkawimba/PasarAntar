#!/usr/bin/env bash
# Runs on the VPS. Dumps PostgreSQL through the running container, verifies the
# gzip stream, keeps BACKUP_KEEP_DAYS days. Cron calls this; see docs/devops/07-backup-restore.md.
set -euo pipefail

DEPLOY_PATH="${DEPLOY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"
OUT="${1:-$DEPLOY_PATH/backups}"
KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"

cd "$DEPLOY_PATH"
mkdir -p "$OUT"

STAMP="$(date +%Y%m%d-%H%M%S)"
FILE="$OUT/pasarantar-$STAMP.sql.gz"

# --clean --if-exists so the dump can be replayed without dropping the database first.
docker compose exec -T postgres \
  sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' \
  | gzip -9 > "$FILE.tmp"

# A dump that does not decompress, or is suspiciously small, is not a backup.
gzip -t "$FILE.tmp"
test "$(stat -c %s "$FILE.tmp")" -gt 1024
mv "$FILE.tmp" "$FILE"

find "$OUT" -name 'pasarantar-*.sql.gz' -mtime +"$KEEP_DAYS" -delete
echo "backup ok: $FILE ($(du -h "$FILE" | cut -f1)), kept ${KEEP_DAYS}d"
