# Pasar Antar

[![CI](https://github.com/Shasangkawimba/PasarAntar/actions/workflows/ci.yml/badge.svg)](https://github.com/Shasangkawimba/PasarAntar/actions/workflows/ci.yml)
[![Release](https://github.com/Shasangkawimba/PasarAntar/actions/workflows/release.yml/badge.svg)](https://github.com/Shasangkawimba/PasarAntar/actions/workflows/release.yml)

Platform titip beli pasar tradisional: pembeli membuat pesanan, Joki berbelanja dan
mengunggah nota, lalu status pesanan diperbarui secara real-time.

**Produksi:** <https://pasarantar.shasangka.my.id> · health: [`/health`](https://pasarantar.shasangka.my.id/health) · rilis `v0.2.0`
(Detail arsitektur, biaya nyata, dan bukti: [`docs/devops/09-portfolio.md`](docs/devops/09-portfolio.md))

## Stack

- Laravel 13 + PHP 8.4
- React + TypeScript + Inertia.js
- PostgreSQL 16
- Redis 7 (cache, session, queue)
- Laravel Reverb (WebSocket)
- Docker Compose + Nginx

## Struktur

| Path | Isi |
|------|-----|
| `app/` | Controller, service, model, policy, job, event |
| `resources/js/` | Halaman dan komponen React |
| `docker/` | Konfigurasi Nginx, PHP, dan entrypoint container |
| `docs/devops/` | Audit dan catatan arsitektur |
| `tests/` | Tes fitur dan unit |

## Jalankan dengan Docker (disarankan)

Prasyarat: Docker Desktop / Docker Engine + Docker Compose.

```bash
cp .env.example .env
docker compose build
docker compose run --rm app php artisan key:generate --show
# salin hasilnya ke APP_KEY di .env
docker compose up -d
docker compose run --rm migrate
```

Buka `http://localhost:8080`.

Migrasi sengaja dijalankan terpisah, bukan otomatis setiap container start, supaya
perubahan skema tidak terjadi tanpa sengaja.

Perintah harian:

```bash
docker compose ps
docker compose logs -f app
docker compose exec app php artisan about
docker compose run --rm migrate
docker compose down
```

## Jalankan tanpa Docker

Siapkan PostgreSQL dan Redis lokal, lalu sesuaikan `DB_HOST` dan `REDIS_HOST` di `.env`
menjadi `127.0.0.1`.

```bash
composer install
npm ci
npm run build
php artisan key:generate
php artisan migrate
composer run dev
```

## Tes

Tes membutuhkan aset frontend karena halaman Inertia memakai manifest Vite.

```bash
composer install
npm ci
npm run build
php artisan test
```

## Produksi (ringkas)

Target: satu VPS Linux dengan Docker Compose, host Nginx, dan HTTPS Let's Encrypt.

1. Isi `.env` produksi: `APP_ENV=production`, `APP_DEBUG=false`,
   `APP_URL=https://domain-anda`, `SESSION_SECURE_COOKIE=true`,
   `VITE_REVERB_HOST=domain-anda`, `VITE_REVERB_PORT=443`, `VITE_REVERB_SCHEME=https`.
2. Ganti `APP_KEY`, `DB_PASSWORD`, dan `REVERB_APP_SECRET` dengan nilai baru.
3. `docker compose up -d --build && docker compose run --rm migrate`
4. Host Nginx mem-proxy `127.0.0.1:8080` (port Docker hanya terbuka di loopback).
5. Pasang sertifikat dengan Certbot.

Detail arsitektur, contoh konfigurasi host Nginx, dan backup ada di
[`docs/devops/01-simple-stack.md`](docs/devops/01-simple-stack.md).

Produksi berjalan lewat tag rilis: `git tag -a vX.Y.Z -m "..." && git push origin vX.Y.Z`
memicu build image ke GHCR, deploy SSH, migrasi, health gate, dan rollback otomatis.
Ringkasan semua tahap: [`docs/devops/README.md`](docs/devops/README.md).

## Yang sengaja tidak dibuat

- Scheduler container berjalan (`schedule:work`) tetapi belum ada task terjadwal.
  Tambahkan task di `routes/console.php` saat dibutuhkan.
- S3: nota disimpan di volume lokal. Pindah ke object storage saat file perlu bertahan
  di luar server.
- Kubernetes, Terraform, service mesh: tidak sebanding dengan kebutuhan satu server.

Audit awal (sebelum penyederhanaan) ada di
[`docs/devops/00-audit.md`](docs/devops/00-audit.md).
