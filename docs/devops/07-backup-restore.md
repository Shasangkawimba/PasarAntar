# Tahap 8 — Backup, uji restore, smoke test

Backup yang belum pernah direstore bukan backup, hanya harapan. Tahap ini menyiapkan bukti:
dump harian, uji restore ke database terpisah, dan smoke test beban ringan.

## 1. Backup harian

Skrip: `scripts/backup-db.sh` (dijalankan di VPS, memakai container `postgres` yang sedang jalan).

```bash
cd /opt/PasarAntar
bash scripts/backup-db.sh
# backup ok: /opt/PasarAntar/backups/pasarantar-20261211-093000.sql.gz (48K), kept 14d
```

Yang dilakukan skrip:

1. `pg_dump` lewat `docker compose exec -T postgres` (konsisten walau aplikasi menulis).
2. Kompresi gzip, lalu `gzip -t` + cek ukuran > 1 KB — dump rusak dianggap gagal.
3. Simpan di `backups/`, hapus yang lebih tua dari `BACKUP_KEEP_DAYS` (default 14).
4. Keluar dengan status ≠ 0 kalau ada langkah gagal, supaya cron bisa menandai error.

### Jadwal di VPS (sekali saja)

```bash
cd /opt/PasarAntar
mkdir -p backups
crontab -e
```

Tambahkan (02:30 setiap hari, log ke file):

```cron
30 2 * * * cd /opt/PasarAntar && bash scripts/backup-db.sh >> backups/backup.log 2>&1
```

Cek besok paginya:

```bash
tail -3 /opt/PasarAntar/backups/backup.log
ls -lh /opt/PasarAntar/backups | tail -3
```

### Offsite (opsional, tapi disarankan sebelum data nyata)

Backup di disk yang sama dengan database ikut hilang kalau VPS hilang. Tambahkan tujuan
offsite, misalnya Backblaze B2 / S3 lewat `rclone`:

```bash
rclone config                       # sekali: buat remote bernama b2
rclone copy /opt/PasarAntar/backups b2:pasarantar-backup --include 'pasarantar-*.sql.gz'
```

Tambahkan baris `rclone` itu ke cron yang sama setelah backup sukses. Belum dikonfigurasi
sekarang (butuh akun dan kredensial Anda).

## 2. Uji restore

Skrip: `scripts/restore-db.sh` — me-restore ke database **terpisah** (`pasarantar_restore_test`)
supaya produksi tidak tersentuh, lalu menghitung jumlah tabel.

```bash
cd /opt/PasarAntar
bash scripts/restore-db.sh backups/pasarantar-20261211-093000.sql.gz
# restore ok: 24 tables in pasarantar_restore_test
```

Skrip menolak menimpa database produksi kecuali `RESTORE_INTO_PROD=yes` diberikan.

**Drill rutin:** minimal sebulan sekali dan **wajib** sebelum migrasi besar. Kalau angka
tabel wajar dan perintah selesai tanpa error, dump itu layak dipercaya.

### Restore bencana (database produksi hilang)

```bash
cd /opt/PasarAntar
docker compose stop app queue scheduler reverb
bash scripts/restore-db.sh backups/pasarantar-XXXX.sql.gz   # dengan RESTORE_INTO_PROD=yes
docker compose start app queue scheduler reverb
curl -fsS http://127.0.0.1:8080/health
```

Catat: user yang dibuat setelah waktu backup akan hilang — itu konsekuensi normal dari
point-in-time restore.

## 3. Smoke test (k6)

```bash
docker run --rm -i grafana/k6 run -e BASE_URL=https://pasarantar.shasangka.my.id - < scripts/k6-smoke.js
```

5 virtual user, 30 detik, menguji `/health` dan `/login`. Gagal kalau error rate > 1% atau
p95 latensi > 800 ms. Ini bukan load test — tujuannya membuktikan rilis baru masih melayani
permintaan dengan benar dari luar.

Jalankan setelah setiap rilis yang menyentuh nginx, PHP, atau database.

## 4. Batas yang diketahui

- Backup ada di disk yang sama dengan database (offsite belum aktif).
- Retensi 14 hari, tanpa enkripsi khusus (disk VPS sudah terenkripsi penyedia? tidak dijamin).
- `pg_dump` menahan beban baca; pada database besar perlu `--format=directory --jobs`.
- tidak ada verifikasi otomatis bahwa cron benar-benar jalan — cek `backups/backup.log`
  seminggu sekali, atau pasang monitor dead-man (healthchecks.io) yang di-ping skrip ini.

