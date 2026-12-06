#!/bin/sh
set -e

# Cache configuration at container start so the same image works in every environment.
php artisan storage:link --force >/dev/null 2>&1 || true
php artisan config:cache
php artisan route:cache
php artisan view:cache

exec "$@"
