# Catatan Belajar — DevOps Pasar Antar

> **Catatan:** ditulis saat Tahap 1 (audit). Setelah Tahap 2, arsitektur berubah: HF dan
> satu-container multi-proses diganti dengan Docker Compose di VPS. Lihat
> [`01-simple-stack.md`](01-simple-stack.md). Prinsip di catatan ini tetap berlaku.

Catatan ini untuk **Anda**, bukan untuk mesin. Tujuannya: setiap perubahan di repo bisa
Anda jelaskan dengan bahasa sendiri saat wawancara. Setiap temuan di `00-audit.md` punya
"kenapa" dan "kalau ditanya, jawab apa".

---

## 1. Cara membaca audit ini

Tiga pertanyaan yang selalu dipakai untuk menilai satu keputusan infrastruktur:

1. **Apa yang bisa gagal?** (proses mati, disk penuh, DB tidak bisa dihubungi, deploy putus
   di tengah jalan)
2. **Kalau gagal, siapa/apa yang terkena?** (data hilang? pengguna melihat stack trace?
   pembayaran/refund salah?)
3. **Bagaimana saya tahu itu gagal?** (health check, log, alert, tes)

DevOps bukan "menambah Docker". DevOps adalah membuat jawaban tiga pertanyaan itu bisa
dibuktikan.

---

## 2. Konsep yang muncul di Tahap 1

### 2.1 Container vs image vs proses

- **Image** = cetakan read-only (hasil `docker build`).
- **Container** = image yang sedang berjalan, punya lapisan tulis sendiri.
- **Proses** = yang benar-benar dieksekusi di dalam container.

Satu container sebaiknya menjalankan **satu tanggung jawab utama**. Di proyek ini satu
container menjalankan Nginx + PHP-FPM + Reverb + queue. Kalau Reverb crash, container tetap
"sehat" karena PID 1 (PHP-FPM) masih hidup. Docker hanya mengawasi PID 1.

> Jawaban wawancara: "Kami memisahkan proses ke container sendiri-sendiri supaya restart,
> scaling, dan observability bisa independen. Satu container multi-proses hanya cocok untuk
> demo, bukan produksi."

### 2.2 Multi-stage build

Stage 1 (`node:20-alpine`) membangun aset frontend. Stage 2 (`alpine:3.22`) hanya membawa
hasil build + source PHP. Tujuannya: image akhir tidak membawa Node.js, source TypeScript,
atau `node_modules`.

Yang belum benar di proyek ini:
- `composer install` dilakukan setelah `COPY .`, sehingga cache Composer selalu batal saat
  source berubah. Solusi: copy `composer.json` + `composer.lock` dulu, install, baru copy
  source. Sama untuk `npm ci`.
- `composer:latest` tidak reproducible. Image harus di-pin (tag/digest).

> Jawaban wawancara: "Layer yang jarang berubah diletakkan paling atas. Dependency di-copy
> dan di-install sebelum source, supaya build cache tidak sia-sia."

### 2.3 Non-root dan least privilege

Container default-nya root. Kalau ada RCE di aplikasi, penyerang mendapat root di container.
`USER app` dengan UID tetap (mis. 10001) mengurangi dampak. `chmod 777` adalah tanda bahwa
proses tidak punya kepemilikan file yang benar; solusinya `chown` ke user aplikasi, bukan
membuka izin ke semua orang.

Catatan khusus: Hugging Face Spaces menjalankan container dengan UID acak. Karena itu
Dockerfile memakai `777`. Saat pindah ke VPS sendiri, UID acak itu tidak berlaku, jadi
`777` tidak lagi punya alasan.

> Jawaban wawancara: "Kami tidak menjalankan aplikasi sebagai root. File yang perlu ditulis
> hanya `storage` dan `bootstrap/cache`, dan kepemilikannya diberikan ke user aplikasi."

### 2.4 Healthcheck

Healthcheck menjawab "apakah container ini benar-benar siap melayani?", bukan sekadar
"apakah prosesnya hidup?". Untuk Laravel minimal:
- `/up` (bawaan Laravel) untuk liveness aplikasi.
- `/health` untuk dependency (DB, Redis) — tetapi jangan bocorkan pesan error ke publik.

`docker-compose.yml` sudah punya healthcheck untuk Postgres dan Redis, **tidak** untuk app.
Tanpa healthcheck, orchestrator tidak tahu kapan harus restart atau menahan trafik.

> Jawaban wawancara: "Healthcheck harus murah, deterministik, dan tidak butuh autentikasi.
> Untuk dependency, saya pisahkan readiness dari liveness supaya DB lambat tidak membuat
> container restart-loop."

### 2.5 Twelve-factor config

Aturan: **konfigurasi lewat environment, bukan file yang di-commit**. Proyek ini sudah
setengah jalan: `.env` dibuat saat runtime dari env platform. Masalahnya:
- `.env` dicetak ke log (`cat`).
- Banyak fallback secret yang diketahui.
- `env()` dipanggil langsung di kode aplikasi (`ReceiptUploadService`), bukan lewat
  `config()`. Saat `config:cache` aktif, `env()` di luar `config/` bisa mengembalikan `null`.
  Ini penyebab kelas bug yang sulit dilacak.

> Jawaban wawancara: "Semua konfigurasi masuk ke `config/*.php` lewat `env()`. Kode aplikasi
> hanya membaca `config()`. Itu syarat supaya `config:cache` aman."

### 2.6 Secret vs config biasa

- `REVERB_APP_KEY` **bukan** rahasia (dikirim ke browser).
- `REVERB_APP_SECRET`, `APP_KEY`, password DB/Redis **rahasia**.
- `APP_DEBUG` bukan rahasia, tetapi **wajib false** di produksi.

Kalau secret pernah bocor: rotasi dulu, baru bersihkan riwayat. Menghapus dari commit
terakhir tidak menghapus dari clone orang lain.

> Jawaban wawancara: "Saya rotasi kredensial, audit akses, lalu baru membersihkan riwayat.
> Rotasi lebih penting daripada menghapus file."

### 2.7 Dependency audit

`composer audit` dan `npm audit` memeriksa advisory yang diketahui. Hasil proyek ini:
60 advisory Composer (11 paket) dan 12 kerentanan npm (1 kritis, 8 tinggi). Angka ini
**bukan** berarti aplikasi pasti bisa dieksploitasi; yang perlu dinilai adalah apakah jalur
kodenya benar-benar dipakai. Tetap harus ditangani sebelum produksi.

Praktik yang benar:
1. Audit di CI, bukan hanya di laptop.
2. Pisahkan dev vs production dependency.
3. Upgrade bertahap, jalankan tes.
4. Jangan `audit fix --force` tanpa membaca changelog.

### 2.8 CI vs CD

- **CI** (Continuous Integration): setiap push/PR diuji otomatis — test, lint, static
  analysis, audit, build, scan image.
- **CD** (Continuous Delivery/Deployment): hasil CI yang lolos dideploy otomatis ke
  staging/produksi, dengan health check dan rollback.

Repo ini belum punya keduanya. Baseline menemukan bahwa tes bahkan butuh `npm run build`
dulu; itu pelajaran penting untuk pipeline: **urutan langkah adalah bagian dari kebenaran**.

### 2.9 Migrasi dan rollback

`start-services.sh` menjalankan `migrate --force` setiap container start. Bahayanya:
- Dua replika start bersamaan → race condition.
- Migrasi gagal di tengah → container tidak pernah siap.
- Rollback image tidak otomatis me-rollback skema DB.

Pola produksi: migrasi dijalankan sebagai **one-off job** sebelum rollout, dengan backup
dan rencana rollback yang jelas. Migrasi harus kompatibel mundur (expand → migrate → contract)
supaya versi lama dan baru bisa hidup berdampingan sebentar.

> Jawaban wawancara: "Kode bisa di-rollback, database belum tentu. Karena itu migrasi
> dipisah dari startup dan selalu didahului backup."

### 2.10 Observability

Tiga pilar:
1. **Log** — kejadian diskrit. Harus terstruktur (JSON) dan tidak memuat secret/PII.
2. **Metric** — angka agregat (latency, error rate, queue depth).
3. **Trace** — perjalanan satu request lintas komponen.

Proyek ini punya log tapi belum terstruktur, dan route debug membocorkan log. `LOG_CHANNEL=single`
juga berarti satu file tumbuh tanpa rotasi.

### 2.11 Backup dan uji restore

Backup tanpa restore test = asumsi. Yang harus dibuktikan:
- `pg_dump` berjalan terjadwal.
- File backup disimpan **di luar** server yang sama.
- Ada prosedur restore yang pernah dijalankan dan dicatat waktunya.
- Ada retensi (mis. harian 7 hari, mingguan 4 minggu) — angka ini kebijakan, bukan hasil
  pengukuran.

---

## 3. Peta temuan → konsep → tindakan

| Temuan | Konsep | Tindakan (tahap) |
|--------|--------|------------------|
| Route debug publik | Attack surface | Hapus/beri auth (4) |
| `APP_DEBUG=true` | Information disclosure | Set false + tes (4) |
| `.env` dicetak | Secret hygiene | Hapus `cat` (4) |
| Reverb fallback secret | Secret management | Wajib env + rotasi (4) |
| Satu container 4 proses | Single responsibility | Pisah service (2) |
| Root + `chmod 777` | Least privilege | `USER` + `chown` (2) |
| Tanpa healthcheck | Reliability | Liveness/readiness (2) |
| 60 + 12 advisory | Supply chain | Audit di CI + upgrade (3) |
| Tanpa CI | Automation | GitHub Actions (3) |
| `.agents`/`testsprite` tracked | Repo hygiene | Keluarkan dari Git (3/9) |
| Tes butuh build aset | Reproducibility | Urutkan pipeline (3) |
| `FILESYSTEM_DISK` | Config correctness | Pindah ke `config()` (2/4) |
| Tanpa scheduler | Background jobs | Service scheduler (2) |
| Nginx tanpa header/limit | Hardening | Perbaiki config (2/5) |
| `main` 23 commit ahead | Source of truth | Sinkronkan + branch protection (3) |

---

## 4. Perintah yang perlu Anda hafal (dan artinya)

```bash
# Melihat apa yang benar-benar berjalan
docker compose ps
docker compose logs -f app
docker stats

# Masuk ke container tanpa menjadi root (jika USER sudah diset)
docker compose exec app sh
docker compose exec app php artisan about

# Audit dependensi
composer audit
npm audit

# Baseline tes (perhatikan urutan)
npm ci && npm run build
php artisan test

# Cek konfigurasi Compose tanpa menjalankan
docker compose config

# Git: memastikan tidak ada secret yang tracked
git ls-files | grep -E '^\.env$'
git log --all --diff-filter=A -- .env

# Mencari file besar / kotor di repo
git ls-files | xargs du -h | sort -h | tail
```

Saat wawancara, jangan hanya menyebut perintah. Sebutkan **apa yang Anda cari** dari
outputnya. Contoh: "`docker compose ps` saya pakai untuk memastikan health status, bukan
hanya `Up`, karena `Up` bisa berarti proses hidup tapi aplikasi tidak siap."

---

## 5. Latihan menjelaskan (isi sendiri)

Jawab dengan 2–4 kalimat, tanpa membaca laporan:

1. Kenapa menjalankan Nginx, PHP-FPM, Reverb, dan queue dalam satu container berbahaya?
2. Kenapa `env()` di dalam service Laravel bisa menjadi `null` setelah `config:cache`?
3. Apa bedanya "backup berhasil" dan "restore berhasil"?
4. Kenapa `composer audit` yang bersih belum tentu berarti aplikasi aman?
5. Kenapa rollback image Docker tidak otomatis menyelamatkan database?

---

## 6. Yang belum saya pahami / perlu konfirmasi

- [ ] Penyedia PostgreSQL/Redis produksi dan siapa yang memegang secret-nya.
- [ ] Apakah route debug masih dipakai untuk troubleshooting.
- [ ] Apakah `FILESYSTEM_DISK` di produksi benar-benar `local` atau `public`.
- [ ] Apakah HF Spaces menerminasi TLS dan meneruskan `X-Forwarded-Proto`.
- [ ] Apakah ada trafik nyata saat ini (menentukan urgensi rotasi secret).

---

## 7. Prinsip yang saya bawa ke tahap berikutnya

1. **Bukti > klaim.** Setiap langkah harus punya perintah verifikasi.
2. **Kecil dan bisa di-rollback.** Commit kecil, deploy kecil, perubahan kecil.
3. **Jangan campur logika bisnis dengan infrastruktur.** Perbaikan DevOps tidak boleh
   mengubah alur pesanan/refund.
4. **Secret tidak pernah masuk repo, log, atau screenshot.**
5. **Tes yang gagal adalah informasi, bukan gangguan.** Baseline 84/85 adalah titik awal
   yang jujur.
