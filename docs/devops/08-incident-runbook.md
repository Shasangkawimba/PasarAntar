# Tahap 8 — Runbook insiden

Tujuan: saat situs bermasalah, jangan berpikir dari nol. Ikuti urutan ini, catat waktu,
lalu tulis postmortem.

## 5 menit pertama

1. Cek dari luar: `curl -s -o /dev/null -w '%{http_code}\n' https://pasarantar.shasangka.my.id/health`
2. Masuk VPS: `ssh first@43.133.133.94`
3. Lihat gambaran: `cd /opt/PasarAntar && docker compose ps`
4. Lihat log yang relevan: `docker compose logs --tail=50 app nginx`
5. Catat jam mulai, gejala, dan apa yang berubah terakhir (`cat .deployed_tag`).

## Gejala → tindakan

| Gejala | Cek cepat | Tindakan |
|---|---|---|
| 502 Bad Gateway | `docker compose ps` (nginx unhealthy?), `docker compose logs --tail=20 nginx` | `docker compose up -d app nginx`; kalau masih, `docker compose restart nginx` |
| 500 di semua halaman | `docker compose logs --tail=50 app` cari `level:500` | Baca stack trace; kalau muncul setelah rilis, rollback |
| `/health` 503 | `docker compose ps postgres redis` | Nyalakan service yang mati; kalau Postgres korup, restore (doc 07) |
| Situs tidak bisa diakses | `curl -sI https://...` dari laptop | Cek VPS hidup (panel Helipod), cek `systemctl status nginx`, cek sertifikat |
| Sertifikat kedaluwarsa | `echo | openssl s_client -connect pasarantar.shasangka.my.id:443 2>/dev/null | openssl x509 -noout -dates` | `sudo certbot renew --force-renewal && sudo systemctl reload nginx` |
| Disk penuh | `df -h /` | `docker image prune -af`, `docker builder prune -f`, hapus backup lama, cek `du -sh /var/log/*` |
| Deploy merah | `gh run view --log-failed` | Deploy.sh sudah rollback otomatis; verifikasi `cat .deployed_tag` dan `/health` |
| Queue menumpuk | `docker compose logs --tail=30 queue` | Cek job gagal (`php artisan queue:failed` di container app) |

## Rollback (paling sering menyelamatkan)

```bash
cd /opt/PasarAntar
cat .deployed_tag                       # tag yang sekarang
git checkout --detach v0.1.2            # tag sebelumnya
APP_IMAGE=ghcr.io/shasangkawimba/pasar-antar-app:v0.1.2 \
NGINX_IMAGE=ghcr.io/shasangkawimba/pasar-antar-nginx:v0.1.2 \
docker compose up -d
curl -fsS http://127.0.0.1:8080/health && echo v0.1.2 > .deployed_tag
```

Ingat: migrasi database **tidak** ikut rollback. Kalau rilis berisi migrasi yang merusak,
rollback image saja tidak cukup — restore backup (doc 07).

## Setelah pulih

- Tulis postmortem maksimal 48 jam kemudian, saat ingatan masih segar.
- Perbaiki akar masalah, bukan gejalanya; tambahkan check CI atau alarm supaya kejadian
  yang sama tertangkap lebih awal.

## Template postmortem

Simpan di `docs/postmortems/YYYY-MM-DD-judul-singkat.md`.

```markdown
# Postmortem: <judul>

- Tanggal: YYYY-MM-DD
- Durasi: mulai HH:MM – pulih HH:MM (WIB), total XX menit
- Dampak: siapa yang terpengaruh, fitur apa, berapa permintaan gagal
- Versi saat kejadian: <tag di .deployed_tag>

## Ringkasan
Dua sampai tiga kalimat: apa yang terjadi dan bagaimana pengguna merasakannya.

## Garis waktu
| Waktu | Kejadian |
|---|---|
| 10:00 | Alarm uptime monitor |
| 10:03 | Cek /health, 503 pada database |
| 10:10 | Rollback ke v0.1.2 |
| 10:12 | Pulih |

## Akar masalah
Penyebab teknis sebenarnya. Bukan "server error", tapi misalnya "container postgres
kehabisan disk karena log tanpa rotasi".

## Yang berjalan baik
Misalnya: rollback otomatis bekerja, alarm masuk 2 menit setelah kejadian.

## Yang perlu diperbaiki
| Tindakan | Pemilik | Tenggat |
|---|---|---|
| Tambah rotasi log | — | — |

## Pelajaran
Satu paragraf, jujur, tanpa menyalahkan orang.
```
