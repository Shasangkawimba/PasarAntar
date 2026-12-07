# 04 — Environment & Rahasia (staging vs production)

Tujuan: satu repo, dua tujuan deploy, dan **tidak ada kredensial di dalam kode**.

## 1. Environment yang sudah aktif

Dibuat lewat GitHub API pada repo ini:

| Environment | Branch yang boleh deploy | Review manual | Dipakai untuk |
|-------------|--------------------------|---------------|----------------|
| `production` | hanya branch terproteksi (`main`) | belum | server VPS asli |
| `staging` | semua branch | belum | uji deploy sebelum rilis |

Cek ulang:

```bash
gh api repos/Shasangkawimba/PasarAntar/environments \
  --jq '.environments[] | {name, deployment_branch_policy}'
```

Yang perlu dipahami:

- **Environment bukan server.** Ia hanya "laci" tempat menyimpan secret dan aturan
  siapa/branch mana yang boleh memakainya.
- `production` dikunci ke *protected branches*. `main` sudah terproteksi (8 cek CI
  wajib hijau), jadi PR dari branch mana pun tidak bisa langsung menyentuh
  kredensial production.
- `staging` sengaja dibiarkan terbuka supaya bisa dites dari branch fitur.

## 2. Daftar secret yang akan dipakai

Belum ada satu pun yang tersimpan — ini rencana saat tahap deploy (tahap 6).

| Nama | Jenis | Isi | Dipakai oleh |
|------|-------|-----|--------------|
| `SSH_HOST` | environment secret | IP/host VPS | workflow deploy |
| `SSH_USER` | environment secret | user deploy (`deploy`) | workflow deploy |
| `SSH_KEY` | environment secret | private key khusus deploy | workflow deploy |
| `SSH_KNOWN_HOSTS` | environment secret | fingerprint host, anti-MITM | workflow deploy |

Aturan yang dipegang:

- **Secret aplikasi** (`APP_KEY`, `DB_PASSWORD`, `REVERB_APP_SECRET`) **tidak** masuk
  GitHub. Itu hidup di file `.env` server, permission `600`, milik user `deploy`.
- `GITHUB_TOKEN` otomatis tersedia di setiap run; tidak perlu dibuat manual.
- Private key yang dipakai CI adalah **key khusus deploy**, bukan key pribadi Anda,
  dan hanya boleh menulis ke direktori rilis di server.

## 3. Menyimpan secret (nanti, saat tahap 6)

```bash
gh secret set SSH_HOST --env production
gh secret set SSH_USER --env production
gh secret set SSH_KEY  --env production < deploy_key
gh secret set SSH_KNOWN_HOSTS --env production < known_hosts
```

Perintah yang sama untuk `--env staging` bila ingin staging terpisah.

Verifikasi hanya nama, bukan nilai:

```bash
gh secret list --env production
```

## 4. Rotasi

Rotasi = mengganti kredensial terjadwal atau saat dicurigai bocor.

| Kredensial | Kapan | Cara |
|------------|-------|------|
| `SSH_KEY` deploy | tiap 6–12 bulan atau saat ada anggota keluar | buat keypair baru, `authorized_keys` server diganti, lalu `gh secret set` |
| `APP_KEY` | **hanya** saat benar-benar bocor | `php artisan key:generate` di server, sesi & cookie lama otomatis tidak valid |
| `DB_PASSWORD` | tiap 6–12 bulan | `ALTER ROLE ... PASSWORD`, ubah `.env`, `docker compose up -d` |
| `REVERB_APP_SECRET` | tiap 6–12 bulan | ubah `.env` (server + build arg frontend), restart `reverb` dan `queue` |

Langkah rotasi key deploy tanpa downtime:

```bash
# di laptop
ssh-keygen -t ed25519 -C "gha-deploy-$(date +%F)" -f deploy_key -N ""

# di server: tambahkan key baru, JANGAN hapus yang lama dulu
echo "<isi deploy_key.pub>" >> ~/.ssh/authorized_keys

# update secret, jalankan deploy, pastikan hijau
gh secret set SSH_KEY --env production < deploy_key

# baru setelah deploy sukses, hapus key lama dari authorized_keys
```

Urutan ini penting: kalau key lama dihapus lebih dulu, deploy berikutnya gagal dan
Anda terkunci di luar.

## 5. Yang sengaja belum dilakukan

- **Reviewer wajib untuk production.** Untuk proyek solo, menambahkan diri sendiri
  sebagai reviewer hanya menambah klik. Aktifkan saat ada kolaborator:
  `Settings → Environments → production → Required reviewers`.
- **Environment `development`.** Developer lokal sudah punya `.env` sendiri; tidak
  ada gunanya membuat environment ketiga.
- **Vault / SOPS / sealed-secrets.** Satu server, satu `.env`, tidak perlu.
