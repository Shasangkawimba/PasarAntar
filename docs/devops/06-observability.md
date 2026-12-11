# Tahap 7 — Observability

Tujuan: saat produksi bermasalah, ada bukti yang bisa dibaca — log terstruktur, health check
yang jujur, dan alarm sederhana. Tidak menambah Prometheus/Grafana karena satu VPS 4 GB belum
butuh dan biayanya tidak sepadan.

## Yang sudah aktif

| Komponen | Lokasi | Catatan |
|----------|--------|---------|
| Log JSON ke stderr | `LOG_CHANNEL=stderr` + `LOG_STDERR_FORMATTER=\Monolog\Formatter\JsonFormatter::class` | stdout/stderr container → driver `json-file` Docker |
| Rotasi log | `docker-compose.yml` → `x-logging` | 10 MB × 3 file per container, tidak akan memenuhi disk |
| `/health` | `routes/web.php` | Cek DB + Redis, `200 ok` / `503 fail`, tanpa detail internal |
| Healthcheck container | `docker-compose.yml` | `app`, `nginx`, `postgres`, `redis`, `queue`, `scheduler`, `reverb` |
| Gate deploy | `scripts/deploy.sh` | `/health` gagal → rollback otomatis |

Set di `.env` server (sekali, lalu `docker compose up -d app queue scheduler reverb`):

```bash
LOG_CHANNEL=stderr
LOG_LEVEL=info
LOG_STDERR_FORMATTER=\Monolog\Formatter\JsonFormatter::class
```

Satu baris log jadi satu objek JSON (`message`, `level`, `channel`, `datetime`, `context`),
sehingga bisa difilter tanpa parsing regex:

```bash
docker compose logs --since 15m app | grep '"level":500'          # error + critical
docker compose logs --since 15m app | grep '"environment":"production"'
docker compose logs -f queue                                       # job yang gagal
docker compose logs --since 1h nginx | grep -v ' 200 '
```

## Health check

- `GET /health` → `{"status":"ok","database":"ok","redis":"ok"}` dengan 200.
- DB atau Redis mati → 503 dan `status: fail`. Endpoint ini publik (tanpa auth) tetapi tidak
  membocorkan versi, kredensial, atau stack trace.
- Dipakai tiga tempat: healthcheck Docker, gate deploy, dan uptime monitor.

## Uptime monitor (langkah manual, ±5 menit)

1. Daftar gratis di UptimeRobot (atau Better Stack) → **Add New Monitor**.
2. Tipe **HTTP(s)**, URL `https://pasarantar.shasangka.my.id/health`.
3. Interval 5 menit, alert ke email. Kata kunci yang diharapkan: `"status":"ok"`.
4. Aktifkan alert kontak; tanpa kontak, monitor hanya jadi hiasan.

Alarm tidak dipasang dari dalam VPS karena kalau VPS mati, alarm dari dalam VPS ikut mati.

## Sentry — keputusan

Belum dipasang. Alasan: butuh akun + DSN, dan saat ini error 500 sudah tercatat di log JSON
lengkap dengan stack trace. Pasang Sentry hanya jika:

- butuh notifikasi error real-time tanpa membuka server, atau
- butuh grouping/trend error antar-rilis.

Kalau nanti dipasang: `composer require sentry/sentry-laravel`, `SENTRY_LARAVEL_DSN` di
GitHub secret + `.env` server, `SENTRY_TRACES_SAMPLE_RATE=0.1`, dan `before_send` untuk
membuang field sensitif (`password`, `token`, `authorization`).

## Yang tidak dikirim ke log

Jangan pernah log: password, token, cookie, header `Authorization`, isi nota, nomor telepon.
Laravel sudah menyensor field `password`/`password_confirmation`; untuk field lain, gunakan
`->except()` pada payload sebelum di-log.

## Batas yang diketahui

- Log hanya bertahan di disk VPS (maks 30 MB per container). Tidak ada agregasi terpusat;
  kalau container dihapus, log ikut hilang. Cukup untuk skala sekarang.
- Tidak ada metrik (CPU, latency percentiles, queue depth). Kalau mulai perlu, tambahkan
  `docker stats` manual dulu sebelum mempertimbangkan Prometheus.
