# 03 — Beli VPS, Install, Deploy (langkah demi langkah)

> Panduan ini menganggap Anda **belum pernah** mengelola server Linux.
> Jalankan perintah satu blok demi satu blok, jangan menyalin semuanya sekaligus.
>
> Harga dan paket adalah snapshot **6 Desember 2026**. Verifikasi di checkout.
> Arsitektur ada di [`01-simple-stack.md`](01-simple-stack.md). Penjelasan istilah ada
> di [`02-learning-guide.md`](02-learning-guide.md).

---

## 1. Apakah 40 GB cukup?

**Untuk aplikasi ini: cukup.** Perkiraan pemakaian disk:

| Isi | Perkiraan |
|-----|-----------|
| Ubuntu Server (minimal) | 4–6 GB |
| Docker engine + image app/nginx/postgres/redis | 2–3 GB |
| Cache build Docker (bisa dihapus kapan saja) | 3–8 GB |
| PostgreSQL + index | 1–2 GB |
| Nota & bukti serah (file gambar) | 1–5 GB |
| Log + OS update cache + sisanya | 2–3 GB |
| **Total** | **±13–27 GB** |

Artinya 40 GB masih menyisakan ruang, **dengan tiga syarat**:

1. Jalankan `docker builder prune -f` setelah setiap deploy (cache build paling rakus).
2. Jangan menyimpan backup di dalam VPS ini (salin ke laptop/cloud).
3. Pantau `df -h`; kalau di atas 80%, bersihkan sebelum penuh.

**Tapi** cek dulu harga total di checkout VPSMurah:

- Konfigurasi di layar Anda: 2 core / 4 GB / 40 GB NVMe = **Rp72.500**.
- Di panel tertulis **"IP dedicated opsional Rp20.000/bulan"**. Server web publik
  butuh IPv4 publik, jadi kemungkinan totalnya **Rp92.500/bulan**.
- Bandingkan dengan **Helipod VPS B Jakarta: 2 vCPU / 4 GB / 60 GB / 1,5 TB =
  Rp95.120**, sudah termasuk IP, backup 1 bulan, dan domain 1 tahun.

Kesimpulan praktis:

- Butuh **QRIS / bayar Rupiah tanpa kartu** → VPSMurah 2/4/40 + IP dedicated.
  Cukup, hemat, dan bisa upgrade disk nanti.
- Tidak masalah bayar dengan cara lain → **Helipod VPS B** masih nilai terbaik
  karena 60 GB + backup + domain sering lebih murah daripada selisih disknya.
- Jangan turun ke 20 GB. Selisih Rp30.000/bulan tidak sebanding dengan waktu yang
  hilang saat disk penuh di tengah demo.

## 2. Apa yang dipilih di panel VPSMurah

| Bagian | Pilihan | Alasan |
|--------|---------|--------|
| OS | **Ubuntu 24.04 LTS** (atau 26.04 LTS kalau hanya itu yang LTS) | Paling banyak panduan, didukung Docker |
| vCPU | 2 | Cukup untuk build + request |
| RAM | 4 GB | Nginx + PHP-FPM + Postgres + Redis + Reverb + queue |
| Disk | 40 GB NVMe | Cukup dengan pruning |
| IP | **Dedicated** (+Rp20.000) | Tanpa ini server tidak bisa diakses publik lewat 80/443 |
| **Install Aplikasi** | **Tidak ada** | Semua service berjalan di Docker; template hanya menambah konfigurasi yang tidak Anda pahami |
| **Control Panel** | **Tidak ada** | Lihat bagian 3 |

Jangan pilih Windows, AlmaLinux, Rocky, atau CentOS untuk panduan ini — perintahnya
berbeda dan komunitasnya lebih kecil untuk pemula.

## 3. Perlu control panel?

**Tidak, untuk sekarang.**

- **cPanel / Plesk / DirectAdmin** — berbayar, berat, dirancang untuk shared hosting
  berbasis PHP langsung. Bertabrakan dengan Docker dan justru menyembunyikan cara
  kerja server.
- **Coolify / Dokploy / Easypanel** — alat bagus, tapi tugasnya mengotomatiskan hal
  yang justru ingin Anda pelajari. Kalau nanti sudah paham Docker + Nginx + HTTPS,
  boleh dicoba di VPS kedua.
- **aaPanel / CyberPanel / Webmin** — panel umum; tidak diperlukan karena semua
  service sudah didefinisikan di `docker-compose.yml`.

Yang **perlu** terpasang di host hanya:

| Paket | Fungsi |
|-------|--------|
| `docker-ce`, `docker-compose-plugin` | Menjalankan aplikasi |
| `git` | Mengambil kode |
| `nginx`, `certbot`, `python3-certbot-nginx` | Reverse proxy + HTTPS |
| `ufw` | Firewall |
| `fail2ban` (opsional) | Blokir percobaan login berulang |
| `htop` (opsional) | Monitoring interaktif |

**Tidak perlu** memasang PHP, Composer, Node, atau PostgreSQL di host. Semuanya
sudah ada di dalam container.

## 4. Login pertama

Dari PowerShell di laptop:

```powershell
ssh root@IP_VPS
```

Masukkan password dari email/panel. Lalu buat user kerja (jangan kerja sebagai root):

```bash
adduser deploy
usermod -aG sudo deploy
```

Pasang SSH key Anda (buat di laptop dulu kalau belum ada):

```powershell
ssh-keygen -t ed25519 -C "vps-pasarantar"
type $env:USERPROFILE\.ssh\id_ed25519.pub
```

Salin baris `ssh-ed25519 ...` yang muncul, lalu di server:

```bash
mkdir -p /home/deploy/.ssh
nano /home/deploy/.ssh/authorized_keys   # tempel isinya, simpan: Ctrl+O, Enter, Ctrl+X
chown -R deploy:deploy /home/deploy/.ssh
chmod 700 /home/deploy/.ssh
chmod 600 /home/deploy/.ssh/authorized_keys
```

Tes di terminal **baru** (jangan tutup sesi root):

```powershell
ssh deploy@IP_VPS
```

Kalau sudah masuk, baru kunci login password:

```bash
sudo tee /etc/ssh/sshd_config.d/00-hardening.conf > /dev/null <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
sudo sshd -t && sudo systemctl restart ssh
```

> Nama file diawali `00-` supaya dibaca sebelum config bawaan provider. Kalau salah,
> Anda bisa terkunci di luar server — karena itu tes login user `deploy` lebih dulu
> dan biarkan sesi root tetap terbuka sampai berhasil.

## 5. Update, timezone, swap

```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y curl git ufw fail2ban htop
sudo timedatectl set-timezone Asia/Jakarta
```

Swap 2 GB (jaring pengaman kalau RAM penuh sesaat):

```bash
sudo fallocate -l 2G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h    # pastikan baris Swap menunjukkan 2,0Gi
```

Kalau `fallocate` gagal, pakai `sudo dd if=/dev/zero of=/swapfile bs=1M count=2048`.

Aktifkan update keamanan otomatis:

```bash
sudo dpkg-reconfigure --priority=low unattended-upgrades
```

## 6. Firewall

```bash
sudo ufw allow OpenSSH
sudo ufw allow 'Nginx Full'
sudo ufw enable
sudo ufw status
```

Hanya port **22, 80, 443** yang terbuka. Port 8080 hanya mendengarkan di
`127.0.0.1`, jadi tidak bisa diakses dari internet.

> Catatan penting: Docker **melewati** UFW untuk port yang di-*publish*. Di proyek ini
> aman karena `docker-compose.yml` mengikat ke `127.0.0.1:8080`. Jangan pernah mengubah
> menjadi `0.0.0.0:8080`, dan jangan publish 5432/6379.

## 7. Install Docker

Ikuti repository resmi Docker (jangan `docker.io` dari Ubuntu, versinya lebih tua):

```bash
sudo apt update
sudo apt install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

sudo tee /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF

sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo usermod -aG docker deploy
```

Logout lalu login lagi agar grup `docker` aktif, kemudian tes:

```bash
docker run --rm hello-world
docker compose version
```

## 8. Domain dan DNS

1. Beli domain (`.my.id` paling murah; Helipod memberi 1 tahun gratis).
2. Di panel DNS, buat **A record**:
   - `@` → IP VPS
   - `www` → IP VPS
3. Tunggu 5–30 menit, cek dari laptop:

```bash
dig +short domain-anda.my.id
```

Harus keluar IP VPS. Jangan lanjut ke HTTPS sebelum ini benar.

## 9. Deploy aplikasi

```bash
cd /opt
sudo git clone -b devops/phase-2 https://github.com/Shasangkawimba/PasarAntar.git
sudo chown -R deploy:deploy /opt/PasarAntar
cd /opt/PasarAntar
```

> `main` sudah dilindungi: perubahan harus lewat PR dan 8 cek CI hijau (tes SQLite +
> PostgreSQL, Pint, Larastan, build frontend, audit dependensi, Gitleaks, Trivy).
> Karena itu clone memakai branch kerja `devops/phase-2`. Setelah PR ke `main`
> di-merge, ganti `-b devops/phase-2` menjadi `-b main`, dan deploy hanya dari commit
> yang tab **Actions**-nya hijau.

Buat `.env` produksi:

```bash
cp .env.example .env
openssl rand -base64 32     # → APP_KEY, tulis dengan awalan base64:
openssl rand -hex 16        # → REVERB_APP_KEY
openssl rand -hex 24        # → REVERB_APP_SECRET
openssl rand -hex 12        # → DB_PASSWORD
shuf -i 100000-999999 -n 1  # → REVERB_APP_ID
nano .env
```

Nilai yang wajib diubah:

```dotenv
APP_ENV=production
APP_DEBUG=false
APP_URL=https://domain-anda.my.id
APP_KEY=base64:HASIL_OPENSSL
SESSION_SECURE_COOKIE=true

DB_PASSWORD=PASSWORD_ACAK

REVERB_APP_ID=ANGKA_ACAK
REVERB_APP_KEY=HASIL_OPENSSL
REVERB_APP_SECRET=HASIL_OPENSSL
# REVERB_HOST=reverb, REVERB_PORT=8080, REVERB_SCHEME=http → biarkan

VITE_REVERB_HOST=domain-anda.my.id
VITE_REVERB_PORT=443
VITE_REVERB_SCHEME=https
```

Kunci file `.env` (hanya pemilik yang boleh membaca):

```bash
chmod 600 .env
```

> Container menjalankan `php artisan config:cache` saat start. Setelah mengubah `.env`,
> pakai `docker compose up -d` (container dibuat ulang), **bukan** `docker compose restart`
> — restart memakai environment lama sehingga perubahan tidak terbaca.

Build dan jalankan:

```bash
docker compose build
docker compose up -d
docker compose --profile tools run --rm migrate
docker compose ps
curl -i http://127.0.0.1:8080/up
curl -i http://127.0.0.1:8080/health
```

`ps` harus menunjukkan `app`, `nginx`, `queue`, `scheduler`, `reverb`, `postgres`, `redis`
berstatus `running`/`healthy`. `/up` dan `/health` harus `200`.

Data demo (opsional, **jangan** di server yang sudah berisi data nyata — akun demo
memakai password `password`):

```bash
docker compose exec app php artisan db:seed --force
```

## 10. HTTPS

Buat reverse proxy host:

```bash
sudo nano /etc/nginx/sites-available/pasar-antar
```

```nginx
server {
    listen 80;
    server_name domain-anda.my.id;

    client_max_body_size 10m;   # samakan dengan batas upload nota

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;      # WebSocket Reverb
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 3600s;
    }
}
```

```bash
sudo ln -s /etc/nginx/sites-available/pasar-antar /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
sudo apt install -y certbot python3-certbot-nginx
sudo certbot --nginx -d domain-anda.my.id
```

Uji perpanjangan otomatis: `sudo certbot renew --dry-run`.

Setelah HTTPS aktif, pastikan `.env` memakai `https` dan port 443 (lihat bagian 9),
lalu:

```bash
docker compose up -d
```

## 11. Verifikasi

| Cek | Cara |
|-----|------|
| Aplikasi hidup | `curl -i https://domain-anda.my.id/up` |
| Database + Redis | `curl -i https://domain-anda.my.id/health` |
| Login | Buka domain, login buyer/joki/admin |
| Upload nota | Buat order → settle → gambar terlihat di `/storage/...` |
| Realtime | Buka dua browser, aksi di satu, lihat browser lain berubah tanpa refresh |
| WebSocket | DevTools → Network → filter `WS` → status `101` |

## 12. Operasi harian

**Deploy versi baru:**

Rilis normal sekarang lewat tag, bukan di server — lihat
[`05-cd-rollback.md`](05-cd-rollback.md):

```bash
git tag -a v0.1.1 -m "v0.1.1" && git push origin v0.1.1
```

Langkah manual di bawah hanya untuk keadaan darurat (CD rusak / server baru sebelum
rilis pertama):

```bash
cd /opt/PasarAntar
git pull
docker compose build
docker compose up -d
docker compose --profile tools run --rm migrate
docker image prune -f
docker builder prune -f
```

> Deploy manual ini tidak melewati CI dan tidak punya rollback otomatis. Sebelum
> `git pull`, pastikan commit terbaru sudah hijau di tab **Actions**. Migrasi yang
> mengubah/menghapus kolom tidak otomatis bisa dibatalkan — baca file migrasinya dulu.

**Lihat log:**

```bash
docker compose logs -f app
docker compose logs -f queue
docker compose ps
journalctl -u nginx -n 50 --no-pager
```

**Backup** (simpan di `/home/deploy/backups`, lalu salin ke laptop):

```bash
mkdir -p /home/deploy/backups
cd /opt/PasarAntar
docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' \
  > "/home/deploy/backups/db-$(date +%F-%H%M).sql"
docker run --rm -v pasarantar_storage:/data -v /home/deploy/backups:/out alpine \
  tar czf "/out/storage-$(date +%F).tar.gz" -C /data .
```

Jadwalkan harian lewat `crontab -e`:

```cron
0 3 * * * cd /opt/PasarAntar && docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' > /home/deploy/backups/db-$(date +\%F).sql
```

Simpan maksimal 7 file, dan **salin ke luar VPS** minimal seminggu sekali:

```powershell
scp deploy@IP_VPS:/home/deploy/backups/*.sql C:\backup\pasarantar\
```

**Disk dan memori:**

```bash
df -h
free -h
docker system df
docker builder prune -f     # aman, hanya menghapus cache build
sudo apt clean
```

**Update sistem** sebulan sekali:

```bash
sudo apt update && sudo apt upgrade -y
docker compose pull      # postgres, redis
docker compose up -d
```

## 13. Kalau bermasalah

| Gejala | Cek |
|--------|-----|
| `502 Bad Gateway` | `docker compose ps` → `app` sehat? `docker compose logs app` |
| `/health` 503 | `docker compose logs postgres redis` |
| WebSocket tidak connect | `.env` harus `VITE_REVERB_PORT=443`, `...SCHEME=https`; sudah `docker compose up -d`; header `Upgrade` ada di host Nginx |
| Upload gagal | `client_max_body_size 10m` di host Nginx; `df -h` penuh? |
| Halaman tanpa CSS | Build frontend gagal → `docker compose build --no-cache nginx` |
| `permission denied` di storage | `docker compose exec app ls -la storage` → pemilik harus `10001` |
| Server lambat lalu mati | `free -h`, `dmesg \| grep -i oom` → tambah swap atau turunkan worker PHP-FPM |
| Disk penuh | `docker system df`, `sudo du -sh /var/lib/docker/*` → `docker builder prune -af` |
| Perubahan `.env` tidak terbaca | Pakai `docker compose up -d` (recreate), bukan `restart`; config di-cache saat container start |
| Deploy ditolak GitHub | `main` dilindungi: buka PR, tunggu 8 cek hijau, baru merge |

## 14. Yang perlu dipelajari (urutan yang masuk akal)

**Minggu 1 — shell dan file**

```bash
pwd; ls -la; cd; cp; mv; rm; mkdir
cat; less; tail -f; grep -r "kata" .
nano file            # Ctrl+O simpan, Ctrl+X keluar
chmod 600 file; chown deploy:deploy file
ps aux; htop; kill PID
```

Pahami: path absolut vs relatif, arti `rwx` pada permission, kenapa `chmod 600` untuk
kunci SSH.

**Minggu 2 — service dan log**

```bash
systemctl status nginx
systemctl restart nginx
journalctl -u nginx -f
ss -tulpn
```

Pahami: proses yang berjalan terus (daemon), port yang mendengarkan, cara membaca log
dari bawah ke atas.

**Minggu 3 — jaringan dan DNS**

```bash
ip a
dig +short domain-anda.my.id
curl -I https://domain-anda.my.id
```

Pahami: IP publik vs privat, A record, perbedaan HTTP/HTTPS, kenapa WebSocket butuh
header `Upgrade`.

**Minggu 4 — Docker**

```bash
docker ps -a
docker compose logs -f app
docker compose exec app sh
docker images; docker volume ls; docker network ls
```

Pahami: image vs container, volume vs bind mount, kenapa `.env` harus di-recreate
(`up -d`) bukan hanya restart aplikasi.

**Latihan yang benar-benar mengajarkan:**

1. Hentikan container `app`, lihat error 502, lalu perbaiki.
2. Ubah `client_max_body_size` jadi `1m`, upload nota besar, lihat gagal, kembalikan.
3. Restore backup ke database kosong di laptop.
4. Ambil snapshot VPS sebelum mengubah Nginx; kembalikan kalau rusak.
5. Baca `man ufw`, `man systemctl`, dan dokumentasi resmi Docker.

**Sumber:** Ubuntu Server Guide, dokumentasi Docker, tutorial DigitalOcean,
`man` di server. Hindari tutorial yang mencampur cPanel/Plesk dengan Docker.

## 15. Checklist keamanan

- [ ] Login root dimatikan, password SSH dimatikan, hanya SSH key
- [ ] UFW aktif: 22/80/443 saja
- [ ] `APP_DEBUG=false`, `APP_ENV=production`
- [ ] `.env` tidak pernah di-commit; `git status` bersih dari secret; permission `600`
- [ ] `DB_PASSWORD`, `REVERB_APP_SECRET`, `APP_KEY` acak dan berbeda dari lokal
- [ ] Port 5432/6379 tidak dipublish
- [ ] HTTPS aktif dan `SESSION_SECURE_COOKIE=true`
- [ ] Backup harian berjalan dan pernah diuji restore
- [ ] `unattended-upgrades` aktif
- [ ] fail2ban aktif untuk SSH (opsional tapi disarankan)
- [ ] Server hanya menjalankan commit yang CI-nya hijau (cek tab Actions)
