# 02 — Panduan Belajar Pasar Antar

> Dokumen ini untuk **Anda**, bukan untuk mesin. Tujuannya agar Anda bisa menjelaskan
> aplikasi ini dengan bahasa sendiri saat interview, dan bisa memilih tempat deploy
> tanpa menebak-nebak.
>
> Harga VPS di dokumen ini adalah **snapshot 6 Desember 2026** dari halaman resmi
> provider. Harga dan promo sering berubah — selalu cek checkout terbaru.
>
> Dokumen audit awal ada di [`00-audit.md`](00-audit.md). Arsitektur deploy ada di
> [`01-simple-stack.md`](01-simple-stack.md).

---

## 1. Gambaran aplikasi

Pasar Antar adalah aplikasi **titip beli pasar tradisional**. Buyer tidak perlu datang
ke pasar; ia membuat pesanan, lalu seorang **Joki** berbelanja atas namanya, mengunggah
nota, dan mengisi nominal belanja sebenarnya. Sistem menghitung selisih uang, lalu
status pesanan diperbarui sampai barang diterima.

### 1.1 Tiga peran

| Peran | Bisa melakukan |
|-------|----------------|
| **Buyer** | Daftar, login, kelola profil, pilih pasar, buat order, lihat order sendiri, lihat settlement, buat komplain |
| **Joki** | Login, lihat order tersedia, ambil order, lihat order yang ditugaskan, ubah status, unggah nota, isi nominal aktual, unggah bukti serah |
| **Admin** | Kelola user dan pasar, monitor order, monitor checklist, monitor komplain, lihat activity log |

### 1.2 Stack

- **Laravel 13 + PHP 8.4** — backend, routing, validasi, ORM, queue, event.
- **React 18 + TypeScript + Inertia.js** — tampilan.
- **PostgreSQL 16** — database utama.
- **Redis 7** — cache, session, queue, pub/sub Reverb.
- **Laravel Reverb** — WebSocket untuk update real-time.
- **Nginx + PHP-FPM** — web server dan pemroses PHP.
- **Docker Compose** — menjalankan semua service.
- **Vite** — build aset frontend.

### 1.3 Peta folder

| Path | Isi |
|------|-----|
| `app/Http/Controllers/` | Menerima request, memanggil service, mengembalikan halaman Inertia |
| `app/Http/Requests/` | Validasi input (`OrderStoreRequest`, `OrderSettleRequest`) |
| `app/Http/Middleware/` | `auth`, `role`, `EnsureUserIsActive`, `HandleInertiaRequests` |
| `app/Models/` | Model Eloquent dan relasi |
| `app/Services/` | **Logika bisnis** (order, settlement, upload, agregasi) |
| `app/Policies/` | Aturan otorisasi per model |
| `app/Jobs/` | Pekerjaan background (`GenerateMasterChecklistJob`) |
| `app/Events/` | Event real-time (`OrderAssigned`, `OrderStatusChanged`, `SettlementUpdated`) |
| `routes/web.php` | Peta URL dan batas role |
| `routes/channels.php` | Siapa yang boleh mendengar channel WebSocket |
| `database/migrations/` | Riwayat perubahan skema database |
| `database/seeders/` | Data demo |
| `resources/js/Pages/` | Halaman React per role |
| `resources/js/Components/` | Komponen UI reusable |
| `resources/js/bootstrap.ts` | Setup Axios + Laravel Echo |
| `resources/views/app.blade.php` | Kerangka HTML + konfigurasi Reverb runtime |
| `tests/Feature/` | Spesifikasi perilaku yang bisa dieksekusi |
| `docker/` | Konfigurasi Nginx, PHP, entrypoint |
| `docs/devops/` | Dokumen audit, arsitektur, dan panduan ini |

---

## 2. Alur kerja dan logika

### 2.1 Status pesanan

```
WAITING_FOR_JOKI
      │  Joki mengambil order
      ▼
   ASSIGNED
      │  Joki mulai belanja
      ▼
   SHOPPING
      │  Joki unggah nota + isi actual_amount
      │  sistem menghitung refund / additional_payment
      ▼
  DELIVERING
      │  Joki unggah bukti serah
      ▼
  COMPLETED
```

`WAITING_FOR_JOKI → CANCELLED` ada di konstanta `TRANSITIONS` di
`app/Services/OrderService.php`, tetapi belum ada route/UI untuk membatalkan order.
Itu salah satu hal yang bisa Anda tanyakan atau tambahkan nanti.

### 2.2 Buyer membuat order

1. Buyer membuka `/markets` → `MarketController@index` → halaman `Buyer/MarketList.tsx`.
2. Pilih pasar → `/orders/create/{market}` → `OrderController@create`.
3. Isi item dan estimasi biaya → `POST /orders`.
4. `OrderStoreRequest` memvalidasi input.
5. `OrderService@createOrder` dalam satu transaksi:
   - membuat `Order` dengan status `WAITING_FOR_JOKI`,
   - membuat `OrderItem`,
   - menulis `ActivityLog` dengan aksi `ORDER_CREATED`,
   - menghapus cache `orders:available`.
6. Buyer melihat order di `/orders`.

### 2.3 Joki mengambil order

1. Joki membuka `/joki/orders` → `OrderController@jokiIndex`.
2. Hanya order `WAITING_FOR_JOKI` yang ditampilkan, di-cache 10 menit.
3. Klik ambil → `POST /joki/orders/{order}/assign`.
4. `OrderPolicy@assign` memastikan user adalah Joki dan order masih `WAITING_FOR_JOKI`.
5. `OrderService@assignOrder`:
   - mengubah status ke `ASSIGNED`,
   - mengisi `assigned_joki_id`,
   - menulis `ActivityLog` `ORDER_ASSIGNED`,
   - mengirim event `OrderAssigned` ke Reverb.
6. Buyer dan admin menerima update real-time.

### 2.4 Joki berbelanja

1. Joki membuka order yang ditugaskan → `/joki/orders/{order}`.
2. Ubah status ke `SHOPPING` → `POST /joki/orders/{order}/status`.
3. `OrderService@updateStatus` memeriksa:
   - transisi status diizinkan,
   - order memang milik Joki tersebut,
   - aturan tambahan saat `COMPLETED`.
4. Setiap perubahan status menulis `ActivityLog` `STATUS_CHANGED` dan mengirim
   event `OrderStatusChanged`.

### 2.5 Settlement

Settlement adalah perhitungan uang setelah belanja.

1. Joki membuka halaman order dan mengisi:
   - file nota (`receipt`),
   - nominal belanja sebenarnya (`actual_amount`),
   - lalu `POST /joki/orders/{order}/settle`.
2. `OrderSettleRequest` memvalidasi input.
3. `ReceiptUploadService@upload` menyimpan file ke disk yang dikonfigurasi.
4. `SettlementService@calculateAndSave` menghitung:

```text
estimated > actual  → refund_amount      = estimated - actual
actual > estimated  → additional_payment = actual - estimated
estimated = actual  → keduanya 0
```

5. Hasil disimpan di `orders` dan dicatat di `ActivityLog` `SETTLEMENT_CALCULATED`.
6. Event `SettlementUpdated` dikirim ke Reverb.

Settlement sengaja sederhana: tidak ada wallet, ledger, atau pembayaran otomatis.
Uang tetap berpindah di luar aplikasi; aplikasi hanya menghitung selisih.

### 2.6 Pengiriman dan penyelesaian

1. Setelah belanja, Joki mengubah status ke `DELIVERING`.
2. Saat barang diserahkan, Joki mengunggah `delivery_proof` dan mengubah status ke
   `COMPLETED`.
3. Sebelum `COMPLETED`, sistem menolak jika:
   - nota belum diunggah,
   - `actual_amount` belum diisi,
   - bukti serah belum ada.
4. Setelah `COMPLETED`, buyer bisa melihat detail dan membuat komplain jika perlu.

### 2.7 Agregasi Master Checklist

Tujuan: Joki tidak perlu bolak-balik ke pasar untuk setiap order. Order dari pasar
dan Joki yang sama digabung menjadi satu daftar belanja.

1. Admin membuka `/admin/checklists` dan klik generate.
2. `POST /admin/checklists/generate` → `MasterChecklistController@triggerAggregation`.
3. Controller menghitung order `ASSIGNED` yang belum punya checklist. Kalau nol,
   tidak ada job yang dijalankan.
4. `GenerateMasterChecklistJob::dispatch()` mengirim job ke queue.
5. Worker menjalankan `AggregationService@aggregateEligibleOrders`:
   - ambil order `ASSIGNED` dengan `lockForUpdate` untuk mencegah race,
   - kelompokkan per `market_id` + `assigned_joki_id`,
   - potong **maksimal 5 order** per checklist,
   - gabungkan item dengan nama yang sama (case-insensitive),
   - buat `MasterChecklist` berstatus `READY_TO_SHOP`,
   - buat `MasterChecklistItem` berisi total kuantitas,
   - tulis `ActivityLog` `CHECKLIST_GENERATED`,
   - hapus cache checklist admin dan Joki.

### 2.8 Realtime

- Tiga event: `OrderAssigned`, `OrderStatusChanged`, `SettlementUpdated`.
- Semua event mengimplementasikan `ShouldBroadcast`.
- Channel: **private** `orders.{orderId}`.
- `routes/channels.php` mengizinkan:
  - admin,
  - Joki yang ditugaskan,
  - buyer pemilik order.
- Browser berlangganan lewat Laravel Echo (`resources/js/bootstrap.ts`).
- Konfigurasi host/port Reverb dikirim dari `resources/views/app.blade.php` ke
  `window.reverbConfig`, jadi bisa berubah tanpa build ulang frontend.

### 2.9 Activity log dan komplain

- `ActivityLog` mencatat aksi penting: order dibuat, order diambil, status berubah,
  settlement dihitung, checklist dibuat.
- `Complaint` dibuat buyer untuk order, lalu admin mengubah statusnya.
- Activity log berguna untuk audit dan debugging: “siapa melakukan apa, kapan”.

### 2.10 Di mana logika berada

| Lapisan | Tanggung jawab | Contoh |
|---------|----------------|--------|
| Route | URL dan middleware role | `routes/web.php` |
| Controller | Terima request, authorize, panggil service, render | `OrderController` |
| Form Request | Validasi input | `OrderStoreRequest` |
| Service | Aturan bisnis dan transaksi | `OrderService`, `SettlementService` |
| Model | Relasi dan casting data | `Order`, `User` |
| Policy | Siapa boleh melakukan apa | `OrderPolicy` |
| Event | Mengirim kabar real-time | `OrderAssigned` |
| Job | Pekerjaan background | `GenerateMasterChecklistJob` |

Aturan penting: **jangan menaruh logika bisnis di controller**. Controller hanya
menerjemahkan HTTP ke service.

---

## 3. Glosarium istilah teknis

### 3.1 Bahasa, framework, frontend

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **PHP** | Bahasa server-side yang menjalankan Laravel. |
| **Laravel** | Framework PHP: routing, ORM, auth, queue, event, migration. |
| **React** | Library UI untuk halaman di `resources/js/Pages`. |
| **TypeScript** | JavaScript dengan tipe; file `.tsx`. |
| **Inertia.js** | Menghubungkan Laravel dan React tanpa API terpisah; Laravel mengirim nama halaman + props, React merender. |
| **Vite** | Build tool frontend; `npm run build` menghasilkan `public/build` + manifest. |
| **Composer** | Manajer dependency PHP (`composer.json`, `vendor/`). |
| **npm** | Manajer dependency JavaScript (`package.json`, `node_modules/`). |
| **MVC** | Model-View-Controller; controller menerima request, model mengakses data, view merender. |
| **SPA** | Single Page Application; aplikasi React yang berjalan sendiri dan bicara ke API. Pasar Antar **bukan** SPA terpisah. |

### 3.2 Server dan request

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **Nginx** | Web server: menyajikan file statis, meneruskan PHP ke PHP-FPM, mem-proxy WebSocket ke Reverb. |
| **PHP-FPM** | Kumpulan worker PHP yang mengeksekusi Laravel. Terpisah dari Nginx. |
| **FastCGI** | Protokol komunikasi Nginx ↔ PHP-FPM (port 9000). |
| **Reverse proxy** | Server di depan yang meneruskan request ke service lain (host Nginx → Nginx container → app/Reverb). |
| **Port** | Pintu jaringan: 80 HTTP, 443 HTTPS, 9000 PHP-FPM, 8080 app, 5432 PostgreSQL, 6379 Redis. |
| **Loopback / `127.0.0.1`** | Alamat yang hanya bisa diakses dari mesin itu sendiri. |
| **Middleware** | Kode yang berjalan sebelum request diproses: `auth`, `role`, `EnsureUserIsActive`. |
| **Session** | State login user; di aplikasi ini disimpan di Redis. |
| **Cookie** | Data kecil di browser; menyimpan ID session. |
| **CSRF** | Perlindungan agar form tidak dikirim dari situs lain; Laravel memakai token. |
| **Healthcheck** | Perintah untuk mengecek service siap; di Compose, `depends_on` menunggu status sehat. |
| **`/up`** | Endpoint bawaan Laravel untuk menandakan aplikasi hidup. |
| **`/health`** | Endpoint aplikasi untuk mengecek database dan Redis (200/503). |

### 3.3 Database dan penyimpanan

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **PostgreSQL** | Database relasional utama. |
| **Redis** | Penyimpanan in-memory: cache, session, queue, dan pub/sub Reverb. |
| **Eloquent ORM** | Lapisan PHP yang memetakan model ke tabel. |
| **Model** | Class entitas: `User`, `Order`, `Market`, `MasterChecklist`, dst. |
| **Relasi** | `belongsTo`, `hasMany`, `hasOne` antar model. |
| **Foreign key** | Kolom yang menunjuk ke tabel lain dan menjaga integritas data. |
| **Migration** | File perubahan skema database yang versional. |
| **Seeder** | Pengisi data awal/demo (`DatabaseSeeder`). |
| **Factory** | Pembuat data palsu untuk test/seed (`UserFactory`). |
| **Transaction** | Operasi database all-or-nothing; kalau satu gagal, semua dibatalkan. |
| **`lockForUpdate`** | Mengunci baris agar tidak diubah proses lain (dipakai saat agregasi). |
| **Index** | Struktur yang mempercepat query. |
| **Race condition** | Dua proses mengubah data yang sama bersamaan sehingga hasilnya tidak konsisten. |
| **`storage:link`** | Membuat symlink `public/storage` ke `storage/app/public` agar file upload bisa diakses browser. |
| **Disk / filesystem** | Tempat menyimpan file: `local`, `public`, atau object storage. |

### 3.4 Queue, cache, dan background job

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **Queue** | Daftar pekerjaan yang dijalankan belakangan; di sini memakai Redis. |
| **Job** | Satu unit pekerjaan background, contoh `GenerateMasterChecklistJob`. |
| **Worker** | Proses yang mengambil dan menjalankan job: `php artisan queue:work`. |
| **Dispatch** | Memasukkan job ke queue. |
| **Cache** | Simpan hasil sementara agar tidak dihitung ulang; contoh `orders:available`, `checklists:admin`. |
| **Cache invalidation** | Menghapus cache saat data berubah agar tidak basi. |
| **Retry** | Mencoba ulang job yang gagal. |
| **Long-running process** | Proses yang hidup terus (worker, Reverb), beda dengan PHP-FPM yang request-response. |

### 3.5 Realtime

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **WebSocket** | Koneksi dua arah yang tetap terbuka antara browser dan server. |
| **Laravel Reverb** | Server WebSocket resmi Laravel; berbicara protokol Pusher. |
| **Broadcasting** | Mengirim event dari Laravel ke client lewat WebSocket. |
| **Event** | Class “sesuatu terjadi”: `OrderAssigned`, `OrderStatusChanged`, `SettlementUpdated`. |
| **Channel** | Nama aliran event, contoh `orders.{orderId}`; akses diatur di `routes/channels.php`. |
| **Private channel** | Channel yang hanya boleh didengar user tertentu (buyer pemilik, Joki yang ditugaskan, admin). |
| **Laravel Echo** | Client JS yang berlangganan channel. |
| **Pusher / pusher-js** | Protokol/client yang kompatibel dengan Reverb. |
| **Pub/sub** | Pola publish/subscribe; Reverb memakai Redis untuk menyebarkan pesan. |

### 3.6 Auth, security, dan arsitektur

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **Authentication** | Siapa Anda: login. |
| **Authorization** | Apa yang boleh Anda lakukan: Policy/Gate. |
| **RBAC** | Role-Based Access Control: buyer, Joki, admin. |
| **Policy** | Class aturan per model, contoh `OrderPolicy`. |
| **Gate** | Facade untuk mengecek izin: `Gate::authorize('settle', $order)`. |
| **Form Request** | Class validasi + otorisasi request, contoh `OrderStoreRequest`. |
| **Validation** | Pengecekan input di server; frontend tidak dipercaya. |
| **Hashing** | Mengubah password jadi hash satu arah (bcrypt). |
| **`APP_KEY`** | Kunci enkripsi Laravel; harus rahasia dan stabil. |
| **Secret** | Password/key yang tidak boleh masuk Git. |
| **Monolith** | Satu aplikasi deployable, bukan microservices. |
| **Service layer** | Logika bisnis di `app/Services`, bukan di controller. |
| **Dependency injection** | Laravel menyuntikkan service ke controller/job secara otomatis. |
| **Aggregation** | Menggabungkan banyak order jadi satu Master Checklist (maks 5). |
| **Settlement** | Perhitungan akhir: refund atau tambahan pembayaran. |
| **Refund** | Uang kembali karena estimasi lebih besar dari belanja aktual. |
| **Additional payment** | Uang tambahan karena belanja aktual lebih besar dari estimasi. |
| **Activity log** | Jejak audit setiap aksi penting. |

### 3.7 Docker dan deployment

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **Docker** | Menjalankan aplikasi dalam container. |
| **Image** | Template read-only hasil build. |
| **Container** | Instance image yang berjalan. |
| **Dockerfile** | Resep build image; di sini multi-stage (frontend, app, nginx). |
| **Docker Compose** | Mendefinisikan banyak container sekaligus (`docker-compose.yml`). |
| **Volume** | Penyimpanan persisten di luar lifecycle container (`pgdata`, `redisdata`, `storage`). |
| **Network** | Jaringan internal Docker; service saling akses lewat nama (`postgres`, `redis`). |
| **Port publishing** | Membuka port container ke host; di sini hanya Nginx di `127.0.0.1:8080`. |
| **Entrypoint** | Perintah yang dijalankan saat container start (`docker/app-entrypoint.sh`). |
| **Multi-stage build** | Build frontend di stage Node, lalu salin hasilnya ke image akhir agar kecil. |
| **Non-root user** | Container berjalan sebagai user biasa (app uid 10001, nginx uid 101), bukan root. |
| **`.env`** | File variabel environment; tidak di-commit. |
| **Config/route/view cache** | Optimasi Laravel: `php artisan config:cache`, `route:cache`, `view:cache`. |
| **Ephemeral filesystem** | Disk container yang hilang saat redeploy; butuh volume/object storage untuk nota. |
| **PaaS** | Platform-as-a-Service (Railway, Render, Fly.io). |
| **VPS** | Virtual Private Server; Anda mengelola OS dan Docker sendiri. |
| **Serverless** | Model di mana kode jalan per request tanpa server tetap; tidak cocok untuk Reverb/queue. |
| **TLS/HTTPS** | Koneksi terenkripsi; sertifikat gratis dari Let's Encrypt/Certbot. |
| **DNS** | Menerjemahkan domain ke alamat IP. |
| **Object storage** | Penyimpanan file seperti S3/R2; alternatif volume lokal. |

### 3.8 Testing dan operasi

| Istilah | Arti di aplikasi ini |
|---------|----------------------|
| **Feature test** | Menguji alur HTTP end-to-end (`tests/Feature`). |
| **Unit test** | Menguji satu unit kecil. |
| **`RefreshDatabase`** | Mengulang database bersih untuk setiap test. |
| **Fake** | Objek palsu untuk test, contoh `Storage::fake`. |
| **Assertion** | Pernyataan yang harus benar dalam test. |
| **CI/CD** | Otomatis build/test/deploy; belum ada di proyek ini. |
| **Logging** | Catatan kejadian; di Docker diarahkan ke `stderr`. |
| **Backup** | Salinan database (`pg_dump`) yang disimpan di luar server. |
| **Snapshot** | Salinan seluruh disk VPS; berguna sebelum upgrade. |

---

## 4. Deploy tanpa VPS

### 4.1 Kenapa Vercel tidak cocok

Pasar Antar adalah **Laravel monolith + Inertia.js**:

- Setiap halaman dirender oleh Laravel (PHP), lalu Inertia mengirim nama halaman +
  data (props) ke React.
- Vercel tidak menjalankan PHP/Laravel.
- Vercel tidak cocok untuk proses panjang seperti **Reverb** (WebSocket) dan
  **queue worker**.

“Frontend di Vercel + backend di Railway” hanya mungkin kalau aplikasi dipecah
menjadi **REST API + SPA terpisah**. Itu perubahan arsitektur besar. Untuk proyek
ini, tidak worth it.

### 4.2 PaaS yang bisa

| Platform | Cocok? | Catatan |
|----------|--------|---------|
| **Railway** | Ya | Docker, Postgres, Redis, volume, WebSocket. Perlu varian Dockerfile “web” yang menjalankan Nginx + PHP-FPM dalam satu container. |
| **Render** | Ya | Web Service, Background Worker, Private Service, Postgres, Key Value. Free tier punya batas/spin-down. |
| **Fly.io** | Ya | Docker, proses web/worker/reverb, volume, Postgres, Redis (Upstash). |
| **Koyeb** | Ya | Docker; Postgres/Redis biasanya eksternal. |
| **Vercel** | Tidak | Tidak menjalankan PHP/Laravel/WebSocket/queue. |

Yang harus dijalankan di PaaS:

| Kebutuhan | Service |
|-----------|---------|
| Web Laravel | 1 service web |
| Queue worker | 1 service, `php artisan queue:work redis` |
| Reverb | 1 service, `php artisan reverb:start` |
| PostgreSQL | plugin/managed database |
| Redis | plugin/managed Redis |
| Nota | volume persisten atau object storage |

Catatan: Dockerfile saat ini dirancang untuk Compose (image `app` dan `nginx`
terpisah). Railway/Render biasanya menjalankan satu container per service, jadi
perlu varian Dockerfile “web” yang menjalankan Nginx + PHP-FPM bersama. Itu
perubahan kecil dan terisolasi.

### 4.3 Opsi demo paling murah

1. **Railway trial/kredit awal** — paling cepat, lalu bayar per pemakaian.
2. **Cloudflare Tunnel dari laptop** — jalankan Docker di laptop, lalu:
   ```bash
   cloudflared tunnel --url http://localhost:8080
   ```
   Anda dapat URL publik gratis. Kekurangan: laptop harus menyala.
3. **Oracle Cloud Always Free** — gratis jangka panjang, tetapi pendaftaran dan
   ketersediaan region bisa menyulitkan.

Untuk interview, URL demo yang hidup sudah cukup. Anda **belum perlu beli VPS**.

---

## 5. Memilih VPS

### 5.1 Kebutuhan stack ini

| Komponen | Perkiraan RAM |
|----------|---------------|
| OS Linux | 200–400 MB |
| Nginx | 10–20 MB |
| PHP-FPM (4–8 worker) | 200–500 MB |
| PostgreSQL | 100–300 MB |
| Redis | 20–100 MB |
| Reverb | 50–100 MB |
| Queue worker | 50–100 MB |
| **Total** | **± 0,7–1,5 GB** |

Belum termasuk cache OS, build Docker, dan lonjakan traffic. Karena itu:

- **1 GB RAM** — terlalu ketat; rawan swap/OOM.
- **2 GB RAM** — minimum; tambahkan swap 2 GB.
- **4 GB RAM** — nyaman untuk stack ini.
- **vCPU 2** — cukup; 1 vCPU akan tersendat saat build dan request bersamaan.
- **Disk 60 GB** — aman; 20 GB cepat penuh oleh image, log, dan data.
- **Bandwidth 1 TB** — lebih dari cukup untuk demo.

### 5.2 Perbandingan provider (snapshot 6 Desember 2026)

Harga di bawah adalah harga bulanan yang tertera di halaman publik. Belum tentu
termasuk pajak, biaya setup, atau biaya IP tambahan. **Cek checkout terbaru.**

| Provider | Paket | vCPU | RAM | Disk | Bandwidth | Harga/bulan | Catatan |
|----------|-------|------|-----|------|-----------|-------------|---------|
| **Helipod** (Jakarta) | VPS S | 2 | 2 GB | 40 GB SSD | 0,5 TB | Rp63.920 | Backup 1 bulan, domain gratis 1 tahun |
| **Helipod** (Jakarta) | VPS A | 2 | 2 GB | 50 GB SSD | 1 TB | Rp79.920 | Backup 1 bulan, domain gratis |
| **Helipod** (Jakarta) | **VPS B** | **2** | **4 GB** | **60 GB SSD** | **1,5 TB** | **Rp95.120** | Backup 1 bulan, domain gratis |
| **Helipod** (Jakarta) | VPS C | 2 | 4 GB | 70 GB SSD | 2 TB | Rp129.520 | Lebih lega |
| **VPSMurah** | Starter | 1 | 1 GB | 20 GB NVMe | — | Rp25.000 | Paling murah, tetapi terlalu kecil |
| **VPSMurah** | **Web** | **2** | **4 GB** | **60 GB NVMe** | — | **Rp102.500** | NVMe, bayar QRIS |
| **VPSMurah** | Aplikasi | 4 | 8 GB | 120 GB NVMe | — | Rp217.500 | Berlebih untuk demo |
| **Biznet Gio** | NEO Lite XS 1.1 | 1 | 1 GB | 60 GB SSD | Free | Rp59.000 | Enterprise NVMe, DDoS |
| **Biznet Gio** | NEO Lite SS 2.2 | 2 | 2 GB | 60 GB SSD | Free | Rp109.000 | Support lokal, IOPS 40K |
| **Biznet Gio** | NEO Lite MS 4.2 | 2 | 4 GB | 60 GB SSD | Free | Rp209.000 | Lebih mahal, lebih established |
| **Rumahweb** | M | 1 | 2 GB | 40 GB SSD | Unlimited | Rp120.000 | Provider lama, support 24/7 |
| **Rumahweb** | L | 2 | 4 GB | 80 GB SSD | Unlimited | Rp245.000 | Paling mahal di kelas ini |
| **IDCloudHost** | Cloud VPS Basic Standard | 2 | 2 GB | 20 GB NVMe | Unlimited | ± Rp87.000–100.000 | Halaman resmi 403 saat dicek; verifikasi manual |
| **IDCloudHost** | Intel/AMD eXtreme | 2 | 2 GB | 20 GB NVMe | Unlimited | ± Rp149.000 | Performa lebih tinggi |

Catatan:
- Harga **Helipod** di atas adalah region **Jakarta**. Region EU lebih murah,
  tetapi latensi ke Indonesia lebih tinggi.
- **VPSMurah** memakai harga per komponen: vCPU Rp2.500/core, RAM Rp5.000/GB,
  NVMe Rp1.500/GB. Baris "Web" di atas adalah **hitungan contoh**: 2×2.500 +
  4×5.000 + 60×1.500 − 12.500 (biaya dasar) = Rp102.500. Nama paketnya bisa
  berbeda saat checkout.
- **Biznet Gio** punya kode promo bulanan/tahunan (mis. diskon 15%/26%). Harga
  bisa lebih rendah saat checkout. Angka di tabel berasal dari halaman publik /
  ringkasan pihak ketiga, bukan dari checkout.
- **Rumahweb** menawarkan cPanel/Plesk opsional pada paket tertentu; tidak perlu
  untuk stack Docker ini.
- **IDCloudHost** memblokir akses otomatis (403), jadi angkanya berasal dari
  sumber pihak ketiga. Buka situsnya langsung sebelum membeli.

### 5.3 Rekomendasi

**Pilihan utama: Helipod VPS B — Jakarta (2 vCPU, 4 GB RAM, 60 GB SSD,
1,5 TB bandwidth, Rp95.120/bulan).**

Alasan:
- Ini harga **2 vCPU / 4 GB / 60 GB** terendah di antara provider yang berhasil
  dicek, dan regionnya **Jakarta** (latensi rendah untuk pengguna Indonesia).
- 4 GB RAM memberi ruang untuk Nginx + PHP-FPM + PostgreSQL + Redis + Reverb +
  queue tanpa langsung swap.
- 60 GB cukup untuk OS, image Docker, database, nota, dan log.
- Sudah termasuk **backup 1 bulan** dan **domain gratis 1 tahun** (.my.id/.web.id/
  .biz.id), yang menghemat biaya tambahan.
- 1,5 TB bandwidth jauh lebih dari cukup untuk demo/interview.

Risiko:
- Helipod adalah provider yang relatif baru. Untuk tugas kuliah dan portofolio,
  ini wajar; tetap simpan backup di luar server dan jangan menyimpan data sensitif
  tanpa perlindungan.
- Baca syarat layanan dan pastikan pembayaran serta refund jelas.

**Alternatif hemat: VPSMurah “Web” (2 vCPU, 4 GB, 60 GB NVMe, Rp102.500/bulan).**
- Kelebihan: NVMe, harga transparan per komponen, bayar QRIS, ada layanan
  database/Redis/object storage jika nanti perlu.
- Kekurangan: sedikit lebih mahal dari Helipod B; provider juga relatif kecil.
- Cocok kalau Anda ingin merakit spesifikasi sendiri atau bayar dengan QRIS.

**Alternatif lebih established: Biznet Gio NEO Lite SS 2.2 (2 vCPU, 2 GB,
60 GB, Rp109.000/bulan).**
- Kelebihan: provider besar, enterprise NVMe, IOPS 40K, DDoS protection,
  support lokal < 3 menit, region Indonesia.
- Kekurangan: RAM hanya 2 GB; tambahkan swap atau pilih MS 4.2 (2 vCPU/4 GB,
  Rp209.000) kalau ingin nyaman.

**Alternatif lain:**
- **Rumahweb L** (2 vCPU/4 GB/80 GB, Rp245.000) — established dan lega, tetapi
  paling mahal di kelas ini.
- **IDCloudHost** — kompetitif, tetapi verifikasi harga dan kualitas support
  secara manual; beberapa ulasan menyebut support kurang konsisten.

**Jangan pilih paket 1 vCPU/1 GB** untuk stack ini. Kalau budget sangat ketat,
pakai 2 GB RAM + swap 2 GB, dan batasi worker PHP-FPM.

### 5.4 Arti spesifikasi VPS

#### vCPU

- **vCPU** adalah inti CPU virtual. 1 vCPU berarti satu “jalur” komputasi.
- Semakin banyak vCPU, semakin banyak proses yang bisa berjalan bersamaan:
  PHP-FPM worker, query PostgreSQL, Reverb, queue, dan build Docker.
- 1 vCPU cukup untuk aplikasi kecil, tetapi saat build (`npm ci`, `composer
  install`) dan request user bersamaan, semuanya antre.
- 2 vCPU adalah titik nyaman untuk stack ini. 4 vCPU berguna kalau traffic naik
  atau Anda sering build di server.
- vCPU biasanya adalah hyperthread dari CPU fisik yang dibagi antar VPS. “2 vCPU”
  tidak selalu berarti dua core fisik penuh.
- Kecepatan satu core juga penting: CPU generasi baru (AMD EPYC Genoa, dsb.)
  biasanya lebih cepat per core daripada CPU lama.

#### RAM

- RAM adalah memori kerja. Semua proses memakai RAM: OS, Nginx, PHP-FPM,
  PostgreSQL, Redis, Reverb, queue.
- Kalau RAM habis, Linux memakai **swap** (disk) yang jauh lebih lambat, atau
  **OOM killer** mematikan proses (bisa PostgreSQL atau PHP-FPM).
- 1 GB: risiko swap/OOM tinggi.
- 2 GB: minimum; tambahkan swap 2 GB.
- 4 GB: nyaman untuk stack ini dan build Docker.
- 8 GB: berlebih untuk demo; berguna kalau traffic atau data tumbuh.

#### SSD, NVMe, dan IOPS

- **SSD** menyimpan OS, aplikasi, database, nota, dan log.
- **NVMe** adalah SSD yang lebih cepat; membantu query database, migrasi, dan
  build.
- **IOPS** (Input/Output Operations Per Second) mengukur berapa banyak operasi
  baca/tulis per detik. IOPS rendah membuat database lambat saat banyak request.
- Kapasitas 20 GB cepat penuh: OS + image Docker + log + database + nota. 40 GB
  cukup; 60 GB aman.
- Disk cepat tidak menggantikan RAM; keduanya berbeda.

#### Bandwidth dan latency

- **Bandwidth** adalah jumlah data yang bisa dipindahkan per bulan (mis. 1 TB).
- **Latency** adalah waktu tempuh request; dipengaruhi jarak server ke pengguna.
- Region **Jakarta** memberi latency terendah untuk pengguna Indonesia.
- **Singapore** sedikit lebih tinggi tetapi masih baik untuk Asia Tenggara.
- **EU/US** paling murah, tetapi latency ke Indonesia bisa jauh lebih tinggi.
- “Unlimited bandwidth” biasanya punya fair-use policy; baca syaratnya.

#### KVM, dedicated IP, backup, DDoS, SLA

- **KVM** adalah virtualization yang mengisolasi VPS dari VPS lain. Docker
  biasanya berjalan baik di KVM. Hindari OpenVZ/LXC kalau ingin Docker.
- **Dedicated IPv4** diperlukan agar server bisa diakses publik. Pastikan sudah
  termasuk; beberapa provider menagih IP terpisah.
- **Backup/snapshot** menyelamatkan Anda sebelum upgrade atau salah konfigurasi.
  Backup database saja tidak cukup; snapshot seluruh disk lebih aman.
- **DDoS protection** membantu saat server diserang; tidak wajib untuk demo,
  tetapi berguna untuk produksi.
- **SLA 99,9%** berarti downtime yang dijanjikan sekitar 43 menit/bulan. Itu
  jaminan layanan, bukan jaminan aplikasi Anda bebas bug.

### 5.5 Checklist setelah membeli VPS

1. Pilih **Ubuntu 24.04 LTS** (atau Debian 12) saat membuat VPS.
2. Login via SSH, buat user non-root, dan pakai SSH key.
3. Aktifkan firewall: hanya port 22, 80, 443.
4. Tambahkan swap 2 GB:
   ```bash
   sudo fallocate -l 2G /swapfile
   sudo chmod 600 /swapfile
   sudo mkswap /swapfile
   sudo swapon /swapfile
   echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
   ```
5. Install Docker + Docker Compose plugin.
6. Clone repo, buat `.env` dari `.env.example`.
7. Isi `APP_KEY`, `DB_PASSWORD`, `REVERB_APP_SECRET`, `APP_URL`, dan variabel
   `VITE_REVERB_*` produksi.
8. `docker compose up -d --build`, lalu `docker compose run --rm migrate`.
9. Pasang host Nginx + Certbot untuk HTTPS.
10. Buat backup otomatis `pg_dump` dan simpan di luar VPS.
11. Pantau dengan `docker stats`, `free -h`, `df -h`, dan log container.

### 5.6 Kapan upgrade

Upgrade kalau salah satu terjadi:
- `free -h` sering menunjukkan swap terpakai tinggi.
- `docker stats` menunjukkan RAM container mendekati batas.
- `df -h` di atas 80%.
- Response time naik saat ada beberapa user bersamaan.
- Build di server sering gagal karena kehabisan memori.

Untuk demo/interview, 2 vCPU/4 GB sudah lebih dari cukup.

---

## 6. Cara membaca kode

Urutan yang disarankan:

1. `README.md` dan `docs/devops/01-simple-stack.md` — apa dan bagaimana menjalankan.
2. `routes/web.php` dan `routes/auth.php` — peta URL dan batas role.
3. `database/migrations/` lalu `app/Models/` — entitas dan relasi.
4. `app/Services/OrderService.php` — inti status lifecycle.
5. `app/Services/SettlementService.php` — matematika refund/tambahan.
6. `app/Services/ReceiptUploadService.php` dan `AggregationService.php` — upload
   dan agregasi.
7. `app/Http/Requests/` — validasi.
8. `app/Policies/` dan `app/Http/Middleware/RoleMiddleware.php` — otorisasi.
9. `app/Http/Controllers/OrderController.php` — HTTP → service.
10. `resources/js/Pages/{Buyer,Joki,Admin}` dan `resources/js/bootstrap.ts` — UI
    dan realtime.
11. `tests/Feature/` — spesifikasi perilaku.
12. `routes/channels.php` dan `app/Events/` — siapa menerima event.

Latihan:
- Jalankan `php artisan route:list --except-vendor`.
- Baca satu test, lalu telusuri kode yang membuat test itu lulus.
- Seed data demo (`php artisan db:seed`) dan login sebagai buyer/Joki/admin.
  Password default factory adalah `password`.
- Ubah satu aturan di branch baru, jalankan test, lihat apa yang rusak, lalu
  kembalikan.

---

## 7. Persiapan interview

### 7.1 Jelaskan aplikasi dalam 60 detik

> “Pasar Antar adalah aplikasi titip beli pasar tradisional berbasis Laravel dan
> React/Inertia. Ada tiga peran: Buyer membuat pesanan dengan estimasi biaya,
> Joki mengambil pesanan, berbelanja, mengunggah nota dan mengisi nominal aktual,
> lalu sistem menghitung refund atau tambahan pembayaran, dan Admin memantau serta
> mengelola. Status pesanan mengikuti alur ketat dari `WAITING_FOR_JOKI` sampai
> `COMPLETED`. Untuk efisiensi, job agregasi mengelompokkan maksimal lima order
> per pasar dan Joki menjadi Master Checklist. Perubahan status dikirim real-time
> lewat Laravel Reverb, dan setiap aksi dicatat di activity log. Stack-nya Laravel
> monolith, PostgreSQL, Redis untuk cache/session/queue, Reverb untuk WebSocket,
> dan Docker Compose untuk deployment.”

### 7.2 Pertanyaan yang mungkin muncul

**Kenapa Inertia, bukan API + SPA?**
Lebih sederhana: satu monolith, auth/session langsung, tidak perlu mengelola dua
aplikasi. Trade-off: tidak bisa memisahkan frontend ke Vercel.

**Kenapa agregasi memakai queue?**
Bisa lambat dan menyentuh banyak data. Queue mencegah request HTTP menunggu, bisa
retry, dan memisahkan beban.

**Kenapa Redis?**
Cepat (in-memory) untuk cache, session, queue, dan pub/sub Reverb.

**Bagaimana mencegah dua Joki mengambil order yang sama?**
Saat ini `assignOrder` mengecek status di luar transaksi, jadi masih ada peluang
race. Perbaikannya: `lockForUpdate()` di dalam transaksi atau atomic
`UPDATE ... WHERE status = 'WAITING_FOR_JOKI'`. Ini jawaban jujur yang menunjukkan
pemahaman, bukan kelemahan yang perlu disembunyikan.

**Bagaimana keamanan file nota?**
Disimpan di disk `public` di volume lokal. Untuk produksi sebaiknya object storage
private + URL sementara (signed URL).

**Apa yang terjadi kalau Reverb mati?**
Web tetap jalan; hanya update real-time berhenti. Event yang di-broadcast lewat
queue bisa hilang/tertunda, jadi perlu reconnect/refresh.

**Kenapa migrasi tidak otomatis saat container start?**
Agar restart tidak mengubah skema, menghindari migrasi bersamaan, dan memberi
kesempatan backup sebelum perubahan.

**Kenapa Postgres/Redis tidak dipublish ke host?**
Hanya Nginx yang perlu diakses dari luar. Database dan Redis cukup di jaringan
internal Docker; mempublish-nya menambah risiko keamanan.

---

## 8. Command cheat sheet

```bash
# Development
composer install
npm ci
npm run build
php artisan key:generate
php artisan migrate
php artisan db:seed
php artisan test
npm run build

# Docker
docker compose build
docker compose up -d
docker compose ps
docker compose logs -f app
docker compose run --rm migrate
docker compose exec app php artisan about
docker compose down

# Health
curl -i http://127.0.0.1:8080/up
curl -i http://127.0.0.1:8080/health

# Database backup
docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' \
  > "backup-$(date +%F-%H%M).sql"

# VPS monitoring
free -h
df -h
docker stats
```

---

## 9. Ringkasan keputusan

- **Deploy tanpa VPS:** Vercel tidak bisa; Railway/Render/Fly/Koyeb bisa dengan
  penyesuaian Dockerfile; demo termurah = Railway trial atau Cloudflare Tunnel.
- **VPS yang disarankan:** Helipod VPS B Jakarta (2 vCPU/4 GB/60 GB/1,5 TB,
  Rp95.120/bulan) untuk nilai terbaik; VPSMurah Web (2/4/60 NVMe,
  Rp102.500) sebagai alternatif; Biznet Gio SS 2.2 (2/2/60, Rp109.000) kalau
  mengutamakan provider established.
- **Spesifikasi minimum:** 2 vCPU, 2 GB RAM + swap 2 GB, 40 GB SSD.
- **Spesifikasi nyaman:** 2 vCPU, 4 GB RAM, 60 GB SSD/NVMe.
- **Jangan** memilih 1 vCPU/1 GB untuk stack ini.

> Harga dan promo dapat berubah. Verifikasi di halaman checkout provider sebelum
> membeli.
