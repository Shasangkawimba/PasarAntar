# 00 — Audit & Baseline DevOps

> **Status:** dokumen historis. Ini audit sebelum penyederhanaan Tahap 2. File seperti
> `start-services.sh` dan `nginx-prod.conf` sudah dihapus. Arsitektur yang berlaku sekarang
> ada di [`01-simple-stack.md`](01-simple-stack.md).

> Tahap 1, hanya baca. Tidak ada file aplikasi yang diubah.
> Branch: `devops/phase-1` · Commit dasar: `05e5232` · Tanggal audit: 2026-12-06
> Lingkungan audit: Windows, PHP 8.4.22, Composer 2.9.5, Node 24.11.1, npm 11.6.2, Docker CLI 27.3.1 (daemon **tidak** berjalan).

## 1. Ringkasan eksekutif

Proyek sudah punya Dockerfile, `docker-compose.yml`, Nginx, dan `start-services.sh`, tetapi
belum layak produksi. Masalah terbesar bukan "belum ada CI", melainkan **permukaan serangan
yang terbuka sekarang**: dua route debug tanpa autentikasi, `APP_DEBUG=true` di produksi,
seluruh isi `.env` dicetak ke log platform, dan password/secret default yang dipakai bila
environment variable tidak diset.

Temuan paling penting:

| ID | Tingkat | Temuan | Bukti |
|----|---------|--------|-------|
| F-01 | Kritis | `/debug-session` publik mengembalikan cookie, isi session, dan env | `routes/web.php:110-121` |
| F-02 | Kritis | `/debug-logs` publik membaca log Laravel, Nginx, PHP, dan `/var/log` | `routes/web.php:123-198` |
| F-03 | Kritis | `APP_DEBUG=true` di-hardcode untuk produksi | `start-services.sh:19` |
| F-04 | Kritis | `.env` lengkap dicetak ke stdout (`cat`) → masuk log platform | `start-services.sh:75-76` |
| F-05 | Tinggi | Secret/key Reverb punya fallback yang diketahui publik | `start-services.sh:61-63` |
| F-06 | Tinggi | Semua proses (Nginx, PHP-FPM, Reverb, queue) dalam satu container, tanpa supervisor | `start-services.sh:114-124` |
| F-07 | Tinggi | Container berjalan sebagai root + `chmod -R 777` | `Dockerfile:88-96` |
| F-08 | Tinggi | 60 advisory Composer (11 paket) dan 12 kerentanan npm (1 kritis, 8 tinggi) | `composer audit`, `npm audit` |
| F-09 | Tinggi | Tidak ada CI/CD, `.github/` tidak ada, tidak ada Dependabot/branch protection | `Test-Path .github` → `False` |
| F-10 | Sedang | File alat AI/agen ikut ter-commit (`.agents`, `skills-lock.json`, `testsprite_tests`) | `git ls-files` |
| F-11 | Sedang | Receipt bisa tersimpan di disk privat lalu URL-nya 404 di produksi; test gagal karena ini | `ReceiptUploadService.php:39-41`, test gagal |
| F-12 | Sedang | Tidak ada scheduler (`schedule:work`/cron) yang dijalankan | `start-services.sh`; `routes/console.php` |
| F-13 | Sedang | Nginx tanpa header keamanan, tanpa `client_max_body_size`, tanpa TLS (TLS diterminasi HF) | `nginx-prod.conf` |
| F-14 | Sedang | `main` lokal 23 commit di depan `origin/main` | `git log origin/main..main` |

## 2. Arsitektur runtime saat ini

### 2.1 Proses, port, dan cara dijalankan

| Proses | Dijalankan oleh | Port / alamat | Restart jika mati? |
|--------|-----------------|---------------|-------------------|
| Nginx | `nginx -g "daemon off;" &` (`start-services.sh:121`) | `7860` (publik) | Tidak diawasi |
| PHP-FPM 8.4 | `exec php-fpm84 -F` (`:124`, PID 1) | `127.0.0.1:9000` (default paket Alpine, *perlu konfirmasi saat build*) | Ya, oleh Docker (PID 1) |
| Laravel Reverb | `php artisan reverb:start --host=127.0.0.1 --port=8090 &` (`:115`) | `127.0.0.1:8090` | Tidak diawasi |
| Queue worker | `php artisan queue:work redis ... &` (`:118`) | tanpa port | Tidak diawasi |
| Scheduler | **tidak dijalankan** | — | — |
| Migrasi | `php artisan migrate --force` saat boot (`:97`) | — | Blokir startup |
| PostgreSQL | eksternal saat di HF; `postgres:16-alpine` saat compose lokal | `5432` | compose: `unless-stopped` + healthcheck |
| Redis | eksternal saat di HF; `redis:7-alpine` saat compose lokal | `6379` | compose: `unless-stopped` + healthcheck |

Catatan:
- `docker-compose.yml` **hanya** berisi `postgres` dan `redis`. Tidak ada service `app`.
  `docker compose up` tidak akan menjalankan aplikasi.
- Di Hugging Face Spaces, container tunggal menjalankan `start-services.sh`; PostgreSQL/Redis
  harus layanan eksternal. Penyedia dan nilainya **perlu konfirmasi**.

### 2.2 Diagram

```mermaid
flowchart LR
    B["Browser / React + Inertia"] -->|"HTTPS"| HF["Hugging Face Spaces edge<br/>TLS termination<br/>(perlu konfirmasi)"]
    HF -->|"HTTP :7860"| N["Nginx"]

    subgraph C["Satu container Docker — start-services.sh"]
        N -->|"FastCGI :9000"| P["PHP-FPM 8.4 (PID 1)"]
        N -->|"WebSocket /app"| R["Laravel Reverb :8090"]
        P --> Q["Queue worker<br/>queue:work redis"]
        S["Scheduler<br/>TIDAK dijalankan"] -.-> DB
    end

    P --> DB[("PostgreSQL :5432")]
    P --> RD[("Redis :6379")]
    P --> FS[("storage/app<br/>lokal di container")]
    R --> RD
    Q --> DB
    Q --> RD

    subgraph L["docker compose lokal (bukan produksi)"]
        PG[("postgres:16-alpine")]
        RS[("redis:7-alpine")]
    end
```

### 2.3 Alur startup (`start-services.sh`)

1. Membaca env HF (`SPACE_HOST`) dan menulis `/var/www/.env` dari nol.
2. Mencetak isi `.env` ke stdout.
3. `chmod -R 777 storage bootstrap/cache`.
4. `storage:link`, lalu `migrate --force`.
5. `config:cache`, `route:cache`, `view:cache`.
6. Menjalankan Reverb dan queue di background, Nginx di background, lalu `exec php-fpm`.

Konsekuensi: kalau Nginx/Reverb/queue mati, container tetap "hidup" karena PID 1 adalah
PHP-FPM. Docker tidak akan me-restart proses yang mati. Ini alasan utama F-06.

## 3. Penilaian Dockerfile & Docker Compose

### 3.1 Dockerfile (`Dockerfile`, 100 baris)

| Aspek | Status | Bukti / dampak |
|-------|--------|----------------|
| Multi-stage | Sebagian | 2 stage: `node:20-alpine` untuk aset, `alpine:3.22` untuk runtime. Tidak ada stage Composer terpisah. |
| Pin versi | Lemah | `node:20-alpine`, `alpine:3.22`, `composer:latest`, paket `php84-*` tanpa versi. Tidak ada digest. |
| Non-root | Tidak | Tidak ada `USER`; container jalan sebagai root. |
| Healthcheck | Tidak | Tidak ada `HEALTHCHECK` di Dockerfile; compose hanya punya healthcheck pg/redis. |
| Ukuran image | **Belum diukur** | `docker info` gagal (daemon mati), jadi build/size tidak dijalankan. Jangan mengarang angka. |
| Cache layer | Buruk | `COPY . /var/www` (baris 59) sebelum `composer install` (baris 65) → setiap perubahan source membatalkan cache Composer. |
| `.dockerignore` | Cukup, bocor | Mengecualikan `.env`, `vendor`, `node_modules`, `tests`, `testsprite_tests`; **tidak** mengecualikan `.agents`, `skills-lock.json`, `AGENTS.md`, `DESIGN.md`, dokumen lain. |
| Rahasia | Berisiko | `.env` dibuat saat runtime; tetapi dicetak ke log. Fallback Reverb secret diketahui. |
| Volume | Tidak | Tidak ada `VOLUME`; storage (receipt, log) hilang saat container diganti. |
| Banyak proses | Ya | Nginx + PHP-FPM + Reverb + queue dalam satu container. |
| Composer | Cukup | `--no-dev --optimize-autoloader`, tetapi `composer:latest` tidak reproducible. |
| Build frontend | Berhasil | Stage 1 menjalankan `npm ci --legacy-peer-deps && npm run build`; runtime Reverb config diambil dari Blade (`resources/views/app.blade.php`), bukan dari `VITE_*` saat build. |

### 3.2 Docker Compose (`docker-compose.yml`, 46 baris)

| Aspek | Status | Bukti / dampak |
|-------|--------|----------------|
| `version: '3.8'` | Usang | `docker compose config` memberi warning dan mengabaikannya. |
| Service aplikasi | Tidak ada | Hanya `postgres` + `redis`; tidak bisa menjalankan app dari compose. |
| Kredensial default | Ada | `${DB_PASSWORD:-pasar_antar_password}` dan user/db default. Aman untuk lokal, **jangan** dipakai produksi. |
| Port ke host | Terbuka | `5432` dan `6379` dipublikasikan ke host (default `0.0.0.0`). |
| Healthcheck | Ada (pg/redis) | Interval 10s, timeout 5s, retries 5. |
| Volume | Ada | `pgdata`, `redisdata`. |
| Resource limit / logging | Tidak ada | Tidak ada `deploy.resources`, `logging`, `read_only`, `cap_drop`. |
| `depends_on` | Tidak relevan | Tidak ada service app. |

## 4. Audit keamanan

### 4.1 Rahasia di repo dan riwayat commit

Yang **tidak** ditemukan:
- `.env` tidak pernah di-commit. `git ls-files --error-unmatch .env` gagal dan
  `git log --all --diff-filter=A -- .env` kosong.
- Pemindaian pola di file tracked (private key, `AKIA...`, `ghp_...`, `APP_KEY=base64`)
  tidak menemukan kecocokan. Pemindaian ini **tidak** menggantikan Gitleaks untuk seluruh
  riwayat; itu dijadwalkan di Tahap 3.

Yang **ditemukan** (placeholder yang bisa menjadi kredensial nyata):
- `start-services.sh:61-63` memakai fallback `REVERB_APP_KEY=pasar_antar_key` dan
  `REVERB_APP_SECRET=pasar_antar_secret` bila env tidak diset.
- `docker-compose.yml:11` memakai fallback `DB_PASSWORD=pasar_antar_password`.
- Nilai asli tidak ditampilkan di laporan ini. File `.env` lokal ada, tetapi untracked.

Tindakan yang disarankan (setelah persetujuan):
1. Pastikan `APP_KEY`, `REVERB_APP_SECRET`, `DB_PASSWORD`, `REDIS_PASSWORD` di-set sebagai
   secret platform (HF/GitHub Environments), bukan fallback.
2. Rotasi `REVERB_APP_SECRET` dan kredensial DB jika pernah berjalan tanpa env tersebut.
3. Hapus `cat /var/www/.env` dari `start-services.sh`.
4. Aktifkan Gitleaks di CI (Tahap 3) untuk memindai seluruh riwayat.

### 4.2 Konfigurasi aplikasi

| Temuan | Lokasi | Dampak |
|--------|--------|--------|
| `APP_DEBUG=true` hardcoded | `start-services.sh:19` | Stack trace, path, query, dan env bocor ke pengguna saat error. |
| Dua route debug publik | `routes/web.php:110-198` | `/debug-session` membocorkan cookie + session; `/debug-logs` membaca log server. |
| Stack trace dikirim ke client | `app/Http/Controllers/OrderController.php:238-256` | Response 500 memuat `file`, `line`, dan 10 frame trace. |
| `/health` membocorkan pesan exception | `routes/web.php:86-108` | Pesan koneksi DB/Redis dapat terlihat publik. |
| `trustProxies(at: '*')` | `bootstrap/app.php:16` | Jika aplikasi dapat diakses langsung, `X-Forwarded-*` bisa dipalsukan. |
| CSRF dimatikan untuk semua route saat `local/testing` | `bootstrap/app.php:28-34` | Aman selama `APP_ENV=production`; berbahaya jika salah set. |
| Fallback secret Reverb | `start-services.sh:61-63` | WebSocket auth memakai secret yang diketahui publik. |
| Cookie `SameSite=None`, `Secure`, `Partitioned` | `start-services.sh:40-42` | Diperlukan untuk iframe HF; perlu diuji ulang saat pindah domain. |
| Tidak ada `config/cors.php` | — | Saat ini hanya web/Inertia same-origin; belum relevan. Perlu ditinjau jika API ditambah. |

### 4.3 Header keamanan Nginx

`nginx-prod.conf` belum menetapkan: `server_tokens off`, HSTS, CSP, `X-Content-Type-Options`,
`Referrer-Policy`, `Permissions-Policy`. Tidak ada `client_max_body_size` (default Nginx 1 MB),
sehingga unggah nota/proof yang lebih besar berpotensi gagal. `location ~ \.php$` juga tidak
memakai `try_files $uri =404`.

Catatan: `X-Frame-Options: DENY` akan mematahkan embedding HF. Jika perlu framing, gunakan
`Content-Security-Policy: frame-ancestors` yang sesuai, bukan `X-Frame-Options`.

### 4.4 Dependensi

Perintah benar-benar dijalankan pada 2026-12-06:

```
composer audit  → 60 advisory, 11 paket (exit 1)
npm audit       → 12 kerentanan: 1 critical, 8 high, 3 moderate (exit 1)
```

Rincian Composer per paket:
`laravel/framework` 24, `league/commonmark` 12, `guzzlehttp/guzzle` 7,
`symfony/http-foundation` 6, `symfony/routing` 3, `symfony/http-kernel` 2,
`symfony/mailer` 2, `guzzlehttp/psr7` 1, `league/flysystem` 1,
`symfony/filesystem` 1, `symfony/mime` 1.

npm: `axios` (langsung, high), `vite` (langsung, high), `shell-quote` (critical, lewat
`concurrently`, hanya dev), `qs`, `browserslist`, `baseline-browser-mapping`, `source-map-js`.
Semua melaporkan `fixAvailable: true`, tetapi upgrade bisa breaking; jangan `audit fix --force`
tanpa persetujuan.

## 5. Kebersihan repo

| Item | Status | Rekomendasi |
|------|--------|-------------|
| `.agents/` (6 file) | Tracked | Keluarkan dari repo atau pindahkan ke tooling lokal; tambahkan ke `.gitignore`. |
| `skills-lock.json` | Tracked | Sama seperti di atas. |
| `testsprite_tests/` (33 file) | Tracked, padahal sudah ada di `.gitignore` | `git rm -r --cached` setelah persetujuan; pertahankan di lokal bila masih dipakai. |
| `.playwright-mcp/`, `test.jpg`, `PasarAntar.png` | Untracked + ignored | Tidak perlu tindakan. |
| `.phpunit.result.cache` | Untracked + ignored | Tidak perlu tindakan. |
| `README.md` | Masih README Laravel + front matter HF | Tulis ulang di Tahap 9. |
| `composer.json` | Masih `laravel/laravel` + deskripsi skeleton | Rapikan di Tahap 9. |
| `.env.example` | Default SQLite/database, tidak cocok dengan produksi (pgsql/redis/reverb) | Samakan di Tahap 4. |
| `.github/` | Tidak ada | Buat CI di Tahap 3. |
| Branch | `main` lokal 23 commit di depan `origin/main`; ada `hf-deploy` dan remote `hf` | Perlu konfirmasi; CI di GitHub hanya melihat `origin`. |
| Ukuran `.git` | 4,3 MB | Wajar. |

## 6. Baseline yang dijalankan

Semua hasil di bawah adalah output nyata, bukan perkiraan.

### 6.1 Working tree

| Perintah | Hasil |
|----------|-------|
| `git status --short` | Bersih |
| `php artisan about` | Laravel 13.16.1, PHP 8.4.22, env `local`, debug ENABLED, broadcast `reverb`, cache `redis`, DB `pgsql`, queue `redis`, session `database` |
| `npx tsc --noEmit` | Lulus (tanpa output) |
| `npm run build` | Sukses, 1009 modul, `app-*.js` 417,70 kB (gzip 133,39 kB), 5,27 s |
| `php artisan test` | 85 tes, 84 lulus, 288 assertion, **1 gagal** |
| `docker compose config` | Valid, warning `version` usang; hanya pg + redis |
| `docker info` | Gagal: daemon Docker Desktop tidak berjalan |

### 6.2 Clone bersih (`%TEMP%\pasarantar-baseline`)

| Skenario | Hasil |
|----------|-------|
| Clone + `composer install` + `key:generate` + `php artisan test` | 85 tes, **73 lulus, 12 gagal**. 11 gagal karena `ViteManifestNotFoundException` (`public/build/manifest.json` tidak ada). |
| Lanjut `npm ci --legacy-peer-deps` + `npm run build` + `php artisan test` | 85 tes, **84 lulus, 1 gagal** — sama dengan working tree. |

Kesimpulan baseline:
1. Build frontend **wajib** sebelum tes, atau tes harus memakai `withoutVite()`. CI harus
   menjalankan `npm ci && npm run build` sebelum `php artisan test`.
2. Kegagalan yang konsisten:
   `SettlementReceiptTest::test_assigned_joki_can_upload_receipt_and_settle`
   (`tests/Feature/SettlementReceiptTest.php:63`).
   Akar masalah: test memakai `Storage::fake('public')` (`:57`), sedangkan
   `ReceiptUploadService` dan `OrderController` memilih disk lewat
   `env('FILESYSTEM_DISK', 'public')` (`ReceiptUploadService.php:39`,
   `OrderController.php:208`). `.env` lokal berisi `FILESYSTEM_DISK=local`, sehingga file
   ditulis ke disk `local` dan assertion ke disk `public` gagal.
3. `env()` di luar folder `config/` juga rapuh saat `config:cache` aktif (nilai bisa menjadi
   `null`). Ini perlu diperbaiki, tetapi menyentuh logika upload — **menunggu persetujuan**.
4. `start-services.sh` mengeset `FILESYSTEM_DISK=local`. Dengan disk `local` yang
   `visibility` default-nya `private`, URL `/storage/...` memerlukan signed URL; URL yang
   disimpan `Storage::disk('local')->url()` tidak ditandatangani, sehingga di produksi
   berpotensi 404. Perilaku aktual **perlu konfirmasi** setelah build/deploy.

## 7. Rencana tahap berikutnya (disesuaikan temuan)

Estimasi di bawah adalah **perkiraan usaha**, bukan hasil pengukuran. Asumsi: 1 orang,
sudah familiar Laravel/Docker, akses server tersedia.

| Tahap | Fokus yang disesuaikan | Estimasi | Risiko utama |
|-------|------------------------|----------|--------------|
| 2 | Pecah container: `app` (php-fpm), `nginx`, `reverb`, `queue`, `scheduler`; multi-stage + stage Composer; user non-root UID tetap; healthcheck; pin digest; `.dockerignore`; `client_max_body_size`; header keamanan; hapus `chmod 777`; migrasi keluar dari entrypoint | 2–3 hari | Reverb/queue tidak bisa lagi `127.0.0.1`; storage harus shared (volume/S3); sesi harus Redis; rollout harus hati-hati |
| 3 | CI: test matrix (build aset dulu), Pint, tambah Larastan, `composer audit`, `npm audit`, Gitleaks, build + Trivy, Dependabot, branch protection | 1–2 hari | Advisory lama bisa langsung menggagalkan CI; perlu kebijakan allowlist |
| 4 | Environment staging/produksi, GitHub Environments, rotasi `REVERB_APP_SECRET`/DB, `APP_DEBUG=false`, hapus route debug, `.env.example` produksi, matriks secret | 0,5–1 hari | Rotasi memutus sesi/WebSocket aktif; perlu jendela maintenance |
| 5 | VPS Linux: SSH key-only, ufw, fail2ban, Nginx + Certbot, domain, Docker | 1–2 hari | Salah konfigurasi firewall bisa mengunci SSH; DNS propagation |
| 6 | CD: GHCR, deploy SSH, migrasi sebagai one-off job, health check, rollback otomatis, tag rilis | 2–3 hari | Rollback aplikasi tanpa rollback DB bisa tidak konsisten; wajib backup sebelum migrasi |
| 7 | Observability: log JSON, `/health` aman, Sentry, uptime monitor, opsional Prometheus/Grafana | 2–3 hari | Biaya layanan; jangan kirim PII/secret ke log |
| 8 | Backup `pg_dump` terjadwal + **uji restore**, k6 smoke, runbook, template postmortem | 2–3 hari | Backup yang tidak pernah direstore tidak bisa dipercaya; butuh storage offsite |
| 9 | Dokumentasi & portofolio: diagram, README produksi, tabel biaya dari quote nyata, bukti screenshot | 1–2 hari | Jangan menulis klaim tanpa bukti |

Urutan yang disarankan: **2 → 4 → 3 → 5 → 6 → 7 → 8 → 9**. Alasan: perbaikan keamanan
(Tahap 4) lebih mendesak daripada CI, dan CI lebih berguna setelah container stabil. Jika
Anda ingin portofolio terlihat lebih cepat, Tahap 3 boleh didahulukan.

## 8. Pertanyaan yang perlu Anda jawab

1. Apakah Hugging Face Spaces satu-satunya lingkungan produksi saat ini? Apakah
   `docker-compose.yml` dipakai di suatu tempat?
2. PostgreSQL dan Redis produksi disediakan oleh apa (Neon, Supabase, Upstash, VPS sendiri)?
   Apakah secret `APP_KEY`, `DB_*`, `REDIS_*`, `REVERB_*` sudah diset di platform?
3. Bolehkah `/debug-session` dan `/debug-logs` dihapus sekarang? Apakah masih dipakai?
4. Bolehkah `.agents/`, `skills-lock.json`, dan `testsprite_tests/` dikeluarkan dari Git
   (tetap ada di lokal)?
5. Penyimpanan nota: tetap lokal (hilang saat redeploy) atau pindah ke S3/volume?
6. Untuk Tahap 5–6: penyedia VPS, spesifikasi, OS, dan domain yang akan dipakai?
7. Apakah 23 commit di `main` lokal yang belum ada di `origin/main` memang disengaja?
   Bolehkah saya push branch `devops/phase-1` ke `origin` (bukan `main`)?
8. Apakah Docker Desktop bisa dijalankan di mesin Anda agar image bisa di-build dan diukur?

## 9. Lampiran: file yang dibaca

`Dockerfile`, `docker-compose.yml`, `nginx-prod.conf`, `start-services.sh`, `.env.example`,
`.dockerignore`, `.gitignore`, `.npmrc`, `composer.json`, `package.json`, `vite.config.js`,
`phpunit.xml`, `README.md`, `DOMAIN_MODEL.md`, `IMPLEMENTATION_ROADMAP.md`,
`PROJECT_OVERVIEW.md`, `skills-lock.json`, `bootstrap/app.php`, `routes/web.php`,
`routes/console.php`, `config/broadcasting.php`, `config/queue.php`, `config/session.php`,
`config/database.php`, `config/filesystems.php`, `config/services.php`,
`app/Http/Controllers/OrderController.php`, `app/Services/ReceiptUploadService.php`,
`resources/js/bootstrap.ts`, `resources/views/app.blade.php`, `tests/` (20 file),
`vendor/laravel/framework/src/Illuminate/Filesystem/FilesystemServiceProvider.php`,
`vendor/laravel/framework/src/Illuminate/Filesystem/ServeFile.php`.

File yang **tidak ada**: `config/cors.php`, `.github/`, dokumentasi deploy sebelumnya,
file backup/monitoring.
