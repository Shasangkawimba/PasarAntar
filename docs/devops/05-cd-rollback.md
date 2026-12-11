# 05 — CD: rilis otomatis, health check, dan rollback

Alur lengkap:

```
git tag v0.1.0 → push tag
      │
      ▼
GitHub Actions "Release"
  1. build image app + nginx
  2. push ke ghcr.io/shasangkawimba/...
  3. ssh ke VPS → scripts/deploy.sh
        - fetch tag, checkout
        - docker compose pull app nginx
        - docker compose run --rm migrate
        - docker compose up -d
        - curl 127.0.0.1:8080/health (30× percobaan)
        - sehat  → simpan tag di .deployed_tag
        - gagal  → checkout tag sebelumnya, up -d, exit 1
```

Deploy tidak dijalankan ulang untuk commit yang sama; setiap rilis = satu tag.

## 1. Sekali saja: siapkan akses SSH untuk CI

Di laptop (bukan di server), buat keypair khusus deploy:

```bash
ssh-keygen -t ed25519 -C "gha-deploy" -f deploy_key -N ""
```

Pasang public key-nya di server (ganti `IP_VPS` dan `ubuntu` bila user Anda lain):

```bash
ssh ubuntu@IP_VPS "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys" < deploy_key.pub
```

Buat known_hosts dan verifikasi fingerprint-nya di panel VPS sebelum disimpan:

```bash
ssh-keyscan -t ed25519 IP_VPS > known_hosts
ssh-keygen -lf known_hosts
```

Simpan sebagai secret environment `production`:

```bash
gh secret set SSH_HOST        --env production --body "IP_VPS"
gh secret set SSH_USER        --env production --body "ubuntu"
gh secret set SSH_KEY         --env production < deploy_key
gh secret set SSH_KNOWN_HOSTS --env production < known_hosts
```

Hapus file key dari laptop setelah selesai (`rm deploy_key known_hosts`). Jangan pernah
menempelkan isi private key ke chat atau commit.

Cek hanya nama secret, bukan nilainya:

```bash
gh secret list --env production
```

## 2. Sekali saja: siapkan server

```bash
sudo chown -R "$USER":"$USER" /opt/PasarAntar   # git fetch harus bisa menulis
test -f /opt/PasarAntar/.env && echo ".env ada"
docker compose version                           # harus v2
```

`.deployed_tag` dibuat otomatis saat rilis pertama yang sehat.

## 3. Sekali saja: izinkan server menarik image

Repo ini publik, jadi cara paling sederhana: setelah build pertama, buka
**GitHub → Packages → `pasar-antar-app` dan `pasar-antar-nginx` → Package settings →
Change visibility → Public**.

Alternatif tanpa membuat image publik: login sekali di server dengan fine-grained token
ber-scope `read:packages`:

```bash
echo TOKEN | docker login ghcr.io -u shasangkawimba --password-stdin
```

## 4. Merilis

Prasyarat: commit sudah di `main` dan CI hijau (branch protection menegakkan ini).

```bash
git checkout main
git pull
git tag -a v0.1.0 -m "Pasar Antar v0.1.0"
git push origin v0.1.0
```

Pantau:

```bash
gh run list --workflow Release --limit 3
gh run watch
```

Environment `production` hanya menerima deploy dari branch `main` dan tag `v*`
(sudah dikonfigurasi).

## 5. Rollback

**Otomatis.** Kalau `/health` tidak `200` dalam ~60 detik, `scripts/deploy.sh`:

1. mencetak 40 baris log `app` dan `nginx`,
2. checkout tag rilis sebelumnya,
3. `docker compose up -d` memakai image tag sebelumnya,
4. keluar dengan status gagal (workflow merah).

**Manual** (kalau perlu turun tangan):

```bash
cd /opt/PasarAntar
cat .deployed_tag                 # tag yang sekarang berjalan
git checkout --detach v0.0.9
APP_IMAGE=ghcr.io/shasangkawimba/pasar-antar-app:v0.0.9 \
NGINX_IMAGE=ghcr.io/shasangkawimba/pasar-antar-nginx:v0.0.9 \
docker compose up -d
curl -fsS http://127.0.0.1:8080/health
echo v0.0.9 > .deployed_tag
```

## 6. Batasan yang harus Anda tahu

- **Migrasi tidak ikut di-rollback.** Rollback hanya menukar image. Karena itu setiap
  migrasi harus *backward compatible* (tambah kolom/tabel dulu, hapus di rilis
  berikutnya). Migrasi yang gagal sebelum `up -d` tidak menyentuh container lama.
- **Downtime singkat.** `up -d` membuat ulang container app; tidak ada zero-downtime
  (tidak ada load balancer dua versi).
- **Satu server.** Kalau VPS mati, CD tidak menolong; itu urusan backup (tahap 8).
- **Tag harus dari `main`.** Tag dari branch lain tidak lolos environment `production`.
- **Image publik** berarti siapa pun bisa menarik image Anda. Tidak ada secret di
  dalam image; `.env` tetap hanya di server.
- **Nginx mengikuti IP container terbaru.** `docker/nginx.conf` memakai resolver Docker
  (`127.0.0.11`) untuk `app` dan `reverb`, jadi `docker compose up -d app` tidak lagi
  menyebabkan 502 sampai nginx direstart.
