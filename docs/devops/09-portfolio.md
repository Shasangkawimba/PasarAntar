# Tahap 9 — Dokumentasi & portofolio

Ringkasan yang bisa dipakai saat menjelaskan proyek ini ke orang lain: apa yang dibangun,
bagaimana alirannya, berapa biayanya, dan bukti yang bisa diperiksa sendiri.

## Aplikasi

- URL produksi: <https://pasarantar.shasangka.my.id>
- Endpoint kesehatan: <https://pasarantar.shasangka.my.id/health>
- Repo: <https://github.com/Shasangkawimba/PasarAntar>
- Stack: Laravel 13 (PHP 8.4) + Inertia 3 + React 19 + TypeScript, PostgreSQL 16, Redis 7,
  Laravel Reverb, Docker Compose, Nginx, GitHub Actions.

## Arsitektur

```mermaid
flowchart LR
    U[Browser] -->|HTTPS 443| H[Host Nginx<br/>Let's Encrypt]
    H -->|127.0.0.1:8080| N[nginx container]
    N -->|fastcgi app:9000| A[app: php-fpm]
    N -->|WebSocket /app| RV[reverb]
    A --> PG[(PostgreSQL 16)]
    A --> RD[(Redis 7<br/>cache, session, queue)]
    QW[queue worker] --> PG
    QW --> RD
    SC[scheduler] --> PG
    GH[GitHub Actions] -->|build + push| GHCR[(GHCR<br/>app & nginx)]
    GH -->|ssh + deploy.sh| H
```

Container yang berjalan: `app`, `nginx`, `queue`, `scheduler`, `reverb`, `postgres`, `redis`.
Port Docker hanya terbuka di `127.0.0.1:8080`; TLS dan domain diurus Nginx host.

## Alur rilis

```mermaid
sequenceDiagram
    participant Dev
    participant GH as GitHub Actions
    participant GHCR
    participant VPS
    Dev->>GH: push tag v*
    GH->>GHCR: build app + nginx
    GH->>VPS: ssh, kirim scripts/deploy.sh
    VPS->>VPS: git checkout tag, pull image
    VPS->>VPS: migrate (container sekali pakai)
    VPS->>VPS: docker compose up -d
    VPS->>VPS: cek /health (maks 60s)
    alt sehat
        VPS->>VPS: tulis .deployed_tag, prune image lama
    else gagal
        VPS->>VPS: kembali ke tag sebelumnya + cek /health
    end
```

Rilis saat ini: `v0.2.0` (lihat `.deployed_tag` di server). Riwayat rilis:
<https://github.com/Shasangkawimba/PasarAntar/actions/workflows/release.yml>.

## Biaya nyata

Harga diambil dari invoice platform, bukan perkiraan.

| Komponen | Spesifikasi | Biaya |
|----------|-------------|-------|
| VPS C Jakarta (Helipod) | 2 vCPU, 4 GB RAM, 70 GB disk | **Rp180.900 / bulan** (invoice `VPS-20261209-0E2A23CD`, dibayar dari wallet) |
| Domain `.my.id` | subdomain `pasarantar.shasangka.my.id` | belum tercatat di invoice Helipod — isi manual |
| GitHub Actions | repo publik | Rp0 (menit gratis untuk repo publik) |
| GHCR (image `app` 224 MB, `nginx` 116 MB) | paket publik | Rp0 |
| TLS Let's Encrypt | 90 hari, auto-renew | Rp0 |
| Uptime monitor (UptimeRobot) | 5 menit | Rp0 (tier gratis) |
| **Total yang tercatat** | | **Rp180.900 / bulan** |

Catatan: VPS diperpanjang otomatis, berlaku sampai 2027-01-08. Tidak ada layanan berbayar
lain (tidak ada database terkelola, tidak ada S3, tidak ada Sentry).

## Bukti yang bisa diperiksa

| Bukti | Cara cek |
|-------|----------|
| CI 8 check wajib hijau | <https://github.com/Shasangkawimba/PasarAntar/actions/workflows/ci.yml> |
| Rilis `v0.2.0` build + deploy sukses | run `48749491737` di halaman Actions → Release |
| Situs hidup + DB + Redis sehat | `curl -s https://pasarantar.shasangka.my.id/health` → `{"status":"ok",...}` |
| TLS valid | `echo \| openssl s_client -connect pasarantar.shasangka.my.id:443 2>/dev/null \| openssl x509 -noout -dates` → 2026-12-09 s.d. 2027-03-09 |
| Tidak ada 502 setelah recreate container | `docker/nginx.conf` memakai resolver Docker (`127.0.0.11`) |
| Rollback tersedia | `.deployed_tag` + `docs/devops/05-cd-rollback.md` |
| Backup bisa direstore | drill: 17 tabel, `users` 3 = produksi (`docs/devops/07-backup-restore.md`) |
| Smoke test beban ringan | k6: 435 check lulus, 0% error, p95 32 ms |
| Disk tidak penuh | `df -h /` → 11 GB terpakai dari 69 GB |
| Log terstruktur | `docker compose logs app \| grep '"level":500'` |

## Screenshot yang perlu diambil manual

Letakkan di `docs/evidence/` (belum ada isinya, ambil sendiri saat tampilan siap):

| File | Isi |
|------|-----|
| `01-home.png` | Halaman utama |
| `02-buyer-order.png` | Form pesanan pembeli |
| `03-joki-workflow.png` | Joki menerima dan memproses pesanan |
| `04-settlement.png` | Ringkasan settlement + nota |
| `05-admin-monitor.png` | Admin memantau pesanan |
| `06-actions-green.png` | Halaman Actions dengan 8 check hijau |
| `07-release-deploy.png` | Run Release sukses |
| `08-uptime-monitor.png` | Dashboard monitor (setelah dipasang) |

## Keputusan yang bisa dijelaskan

| Keputusan | Alasan |
|-----------|--------|
| Monolith Laravel, bukan microservice | Satu tim, satu domain, satu server; microservice menambah biaya operasional tanpa manfaat |
| Docker Compose, bukan Kubernetes | 7 container di satu VPS; orchestrator menambah kompleksitas yang tidak dibayar hasilnya |
| Image `postgres`/`redis` dari upstream | Bukan kode kita; membangun ulang berarti memelihara patch keamanan orang lain |
| Nginx host + Certbot | TLS dan rate limit di lapisan luar; container tetap sederhana dan port hanya loopback |
| Rilis lewat tag, bukan push ke `main` | Setiap deploy punya nomor versi yang bisa di-rollback |
| Tanpa Prometheus/Grafana | Kebutuhan masih bisa dijawab log + `/health`; menambah stack monitoring butuh RAM dan biaya |
| Tanpa wallet/ledger | Di luar lingkup; settlement hanya `estimated`, `actual`, `refund`, `additional` |

## Batasan yang jujur

- Satu VPS: tidak ada redundansi; VPS mati = situs mati (backup dan runbook sudah ada).
- Belum ada offsite backup dan uptime monitor aktif — dua langkah manual yang tersisa.
- Deploy punya downtime singkat (container dibuat ulang), bukan zero-downtime.
- Rollback aplikasi belum pernah diuji di produksi dengan sengaja merilis versi rusak.
