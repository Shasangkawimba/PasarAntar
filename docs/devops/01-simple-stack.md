# 01 — Arsitektur Sederhana (VPS + Docker Compose)

Dokumen ini menggantikan arsitektur HF Space yang lama. Tujuannya: cukup untuk produksi
satu server, cukup sederhana untuk dipelajari, dan tidak menambah alat yang belum dibutuhkan.

## Diagram

```mermaid
flowchart LR
    U["Browser"] -->|"HTTPS"| HN["Host Nginx + Certbot<br/>VPS"]
    HN -->|"HTTP 127.0.0.1:8080"| N["nginx container"]

    subgraph D["Docker Compose"]
        N -->|"FastCGI :9000"| A["app<br/>PHP-FPM"]
        N -->|"WS /app"| R["reverb<br/>:8080"]
        A --> P[("postgres<br/>:5432")]
        A --> RD[("redis<br/>:6379")]
        Q["queue<br/>queue:work"] --> P
        Q --> RD
        S["scheduler<br/>schedule:work"] --> P
        S --> RD
        R --> RD
        M["migrate<br/>one-off"] --> P
        A --- V[("volume storage<br/>nota")]
        N -.->|"baca"| V
    end
```

## Services

| Service | Image / target | Port | Fungsi |
|---------|----------------|------|--------|
| `nginx` | `Dockerfile` target `nginx` | `127.0.0.1:8080` | Serve aset statis, proxy PHP dan WebSocket |
| `app` | target `app` | internal `9000` | PHP-FPM, menjalankan Laravel |
| `queue` | image app | — | `queue:work redis` |
| `scheduler` | image app | — | `schedule:work` (siap untuk task terjadwal) |
| `reverb` | image app | internal `8080` | WebSocket Laravel Reverb |
| `postgres` | `postgres:16-alpine` | internal `5432` | Database |
| `redis` | `redis:7-alpine` | internal `6379` | Cache, session, queue |
| `migrate` | image app | — | One-off `migrate --force` (profile `tools`) |

Hanya `nginx` yang membuka port ke host, dan hanya di `127.0.0.1`. Database dan Redis tidak
dipublikasikan ke internet.

## Kenapa begini

- **Nginx dan PHP-FPM dipisah** supaya masing-masing bisa restart tanpa mematikan yang lain.
- **Queue dan Reverb dipisah** karena keduanya proses long-running; kalau digabung, satu
  crash mematikan yang lain.
- **Scheduler terpisah** (`schedule:work`) supaya task terjadwal tidak bergantung pada container web.
  Saat ini `routes/console.php` belum punya task, jadi service ini menganggur; biayanya kecil
  dan menghindari perubahan arsitektur saat task pertama ditambahkan.
- **Tidak ada S3** karena volume lokal cukup untuk satu server. Konsekuensinya: backup harus
  disalin ke luar server.
- **Migrasi tidak di entrypoint** supaya restart container tidak mengubah skema database.

## Environment penting

| Variabel | Local Docker | Produksi |
|----------|--------------|----------|
| `APP_ENV` | `local` | `production` |
| `APP_DEBUG` | `false` | `false` |
| `APP_URL` | `http://localhost:8080` | `https://domain-anda` |
| `SESSION_SECURE_COOKIE` | `false` | `true` |
| `DB_HOST` / `REDIS_HOST` | `postgres` / `redis` | tetap nama service |
| `VITE_REVERB_HOST` | `localhost` | `domain-anda` |
| `VITE_REVERB_PORT` | `8080` | `443` |
| `VITE_REVERB_SCHEME` | `http` | `https` |
| `REVERB_HOST` | `reverb` | `reverb` |
| `REVERB_PORT` / `REVERB_SCHEME` | `8080` / `http` | `8080` / `http` |

`REVERB_HOST` dipakai server untuk mem-publish event ke Reverb. `VITE_REVERB_*` dipakai
server untuk mengirim konfigurasi ke browser (lihat `config/services.php` dan
`resources/views/app.blade.php`). Untuk produksi, browser harus memakai domain + 443 + https.

## Deploy pertama di VPS

```bash
# 1. Prasyarat (Ubuntu/Debian)
sudo apt update
sudo apt install -y docker.io docker-compose-plugin nginx certbot python3-certbot-nginx

# 2. Ambil kode
git clone https://github.com/Shasangkawimba/PasarAntar.git
cd PasarAntar
git checkout devops/phase-2   # ganti dengan branch/tag yang mau dideploy

# 3. Konfigurasi
cp .env.example .env
nano .env   # isi APP_KEY, DB_PASSWORD, REVERB_APP_SECRET, APP_URL, VITE_REVERB_*

# 4. Jalankan
docker compose up -d --build
docker compose --profile tools run --rm migrate

# 5. Cek
docker compose ps
curl -i http://127.0.0.1:8080/up
curl -i http://127.0.0.1:8080/health
```

Host Nginx (sebelum Certbot):

```nginx
server {
    listen 80;
    server_name domain-anda;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 3600s;
    }
}
```

Aktifkan dan pasang sertifikat:

```bash
sudo ln -s /etc/nginx/sites-available/pasar-antar /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
sudo certbot --nginx -d domain-anda
```

Setelah HTTPS aktif, ubah `.env`:

```dotenv
APP_URL=https://domain-anda
SESSION_SECURE_COOKIE=true
VITE_REVERB_HOST=domain-anda
VITE_REVERB_PORT=443
VITE_REVERB_SCHEME=https
```

lalu `docker compose up -d` agar container membaca environment baru.

## Health check

- `/up` — aplikasi Laravel hidup (dipakai healthcheck Nginx container).
- `/health` — database dan Redis (mengembalikan `200` atau `503`, tanpa pesan error internal).
- `docker compose ps` — status container dan health.

## Backup dan restore

Backup:

```bash
docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' \
  > "backup-$(date +%F-%H%M).sql"
```

Restore (uji di database kosong, bukan di produksi):

```bash
cat backup-2026-01-01-0300.sql | \
  docker compose exec -T postgres sh -c 'psql -U "$POSTGRES_USER" "$POSTGRES_DB"'
```

Backup yang tidak pernah direstore belum terbukti. Simpan salinan di luar VPS.

## Batasan yang harus Anda tahu

- Satu server = satu titik kegagalan. Deploy menyebabkan downtime singkat.
- Volume lokal hilang jika server hilang; backup offsite wajib.
- Redis tidak memakai password karena hanya ada di network Docker internal. Jangan pernah
  publish port `6379`.
- Log memakai `json-file` dengan rotasi 10 MB × 3 file; belum ada log terpusat.
- CI ada (8 job di `.github/workflows/ci.yml`), tetapi CD, monitoring, dan backup otomatis
  belum. Itu tahap berikutnya.
