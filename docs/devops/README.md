# DevOps — Pasar Antar

Catatan kerja dari audit sampai produksi. Urut dibaca dari atas.

| # | Dokumen | Isi | Status |
|---|---------|-----|--------|
| 0 | [00-audit.md](00-audit.md) | Audit awal, temuan, rencana bertahap | selesai |
| 1 | [01-simple-stack.md](01-simple-stack.md) | Arsitektur target dan contoh konfigurasi host | selesai |
| 2 | [02-learning-guide.md](02-learning-guide.md) | Panduan belajar per keputusan | selesai |
| 3 | [03-vps-setup.md](03-vps-setup.md) | Setup VPS, SSH, firewall, Nginx, TLS | selesai |
| 4 | [04-environments-secrets.md](04-environments-secrets.md) | Environment, secret, rotasi | selesai |
| 5 | [05-cd-rollback.md](05-cd-rollback.md) | GHCR, deploy SSH, rollback | selesai |
| 6 | [06-observability.md](06-observability.md) | Log JSON, health check, uptime, Sentry | selesai (monitor eksternal manual) |
| 7 | [07-backup-restore.md](07-backup-restore.md) | Backup harian, uji restore, k6 | selesai |
| 8 | [08-incident-runbook.md](08-incident-runbook.md) | Prosedur insiden + template postmortem | selesai |
| 9 | [09-portfolio.md](09-portfolio.md) | Diagram, biaya nyata, bukti | selesai |

Bukti ringkas: `https://pasarantar.shasangka.my.id/health`, image `ghcr.io/shasangkawimba/pasar-antar-app:v0.2.0`.
