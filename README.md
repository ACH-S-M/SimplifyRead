# Baca untuk Android

Proyek Flutter `readlyynes` ini memakai label aplikasi **Baca** sesuai PRD. Id Android masih `com.example.readlyynes`. Penandatanganan rilis perlu disiapkan sebelum distribusi. Folder iOS dan web bawaan proyek tidak termasuk implementasi ini.

## Menjalankan dari PowerShell

Gunakan Flutter stable 3.50.2, Dart 3.14.2, Android SDK yang terdeteksi oleh `flutter doctor -v`, serta JDK yang mendukung toolchain 17. Jalankan dari folder `readlyynes`. Saat persiapan pertama diperlukan akses tulis ke cache SDK dan koneksi untuk paket Pub, Gradle, PDFium dan font.

```powershell
flutter doctor -v
.\tool\build.ps1
```

Skrip memanggil Pub, mengambil font, membuat data uji sintetis, menjalankan pemeriksaan Java dan Dart, menganalisis proyek, menjalankan tes widget serta membangun APK debug. Hasil build yang berhasil berada di `build/app/outputs/flutter-apk/app-debug.apk`. Untuk menjalankan langsung di Android tanpa langkah uji lengkap gunakan perintah berikut.

```powershell
flutter pub get
dart tool/fonts.dart
dart tool/trocr.dart
flutter run
```

`tool/fonts.dart` mengunduh font variabel Inter dan Source Serif 4, versi tegak dan miring beserta lisensi SIL OFL dari [Inter](https://github.com/google/fonts/tree/main/ofl/inter) dan [Source Serif 4](https://github.com/google/fonts/tree/main/ofl/sourceserif4). Flutter membundel direktori `assets/fonts/` saat build. Aplikasi membaca font lokal dan mendaftarkan lisensi. Jika tahap unduh dilewati, aplikasi memakai font pengganti sistem. Tidak ada unduhan font saat membaca.

## Struktur dan penyimpanan

- `lib/core` memuat lokasi PDF dan DOCX, pencarian teks lintas run, warna, tipografi, dan tema Material 3.
- `lib/library` berisi Beranda, Favorit, LibraryCubit dan antarmuka Repository yang disuntik lewat konstruktor. SQLite v1 menggunakan parameter terikat, hash unik, foreign key dan cascade untuk penanda. Migrasi berikutnya harus menaikkan versi basis data dan menambah langkah di onUpgrade.
- `lib/reader` berisi adapter PdfReader dan DocxReader, kontrol, pencarian, penanda, serta tampilan Word. Posisi disimpan setelah 500 ms dan saat keluar atau aplikasi masuk latar. Nomor PDF ditampilkan mulai satu. DOCX menggunakan indeks blok stabil untuk file yang sama dan offset proporsional.
- `lib/settings` mengatur tema aplikasi, tampilan dan ukuran Word serta ukuran salinan.
- MainActivity menggunakan Storage Access Framework untuk membaca URI. Salinan sementara dibuat di noBackupFilesDir dengan SHA-256 selama streaming. Salinan yang lolos validasi diganti namanya berdasarkan hash. Startup membersihkan sisa impor dan memulihkan penghapusan yang terputus. Aplikasi tidak meminta akses semua file. DOC lama hanya diteruskan melalui intent baca sementara setelah konfirmasi.
- Parser `Docx.java` menggunakan ZipFile, SAX dan DOM di worker Android. Isolate Dart menangani hasil kanal dan menyiapkan indeks teks. Pemilihan API Android ini menghindari kebutuhan file_picker, path_provider, archive dan xml dalam build produksi. SHA-256 menggunakan MessageDigest bawaan Android.
- Paket utama tercantum di [pubspec.yaml](pubspec.yaml). [material_ui](https://pub.dev/packages/material_ui/license), [flutter_bloc](https://pub.dev/packages/flutter_bloc/license), [pdfrx](https://pub.dev/packages/pdfrx/license), [sqflite](https://pub.dev/packages/sqflite/license) dan [scrollable_positioned_list](https://pub.dev/packages/scrollable_positioned_list/license) menangani UI, state, PDF, SQLite, dan navigasi blok. [crypto](https://pub.dev/packages/crypto/license) dipakai di tes integrasi.

## Batas format

- PDF hingga 512 MiB. PDF hasil pindai tetap terlihat tanpa OCR. Pencarian membutuhkan teks. Dokumen terkunci atau terenkripsi tidak didukung.
- DOCX hingga 48 MiB, 2.048 entri ZIP, 16 MiB per entri dan 48 MiB hasil dekompresi kumulatif. XML UTF-8 hingga 5 MiB per bagian, kedalaman 64, total 90.000 elemen, maksimal 128 atribut per elemen dan 15.000 blok. DTD, deklarasi entitas, jalur absolut dan traversal ditolak. Makro dan relasi eksternal tidak dijalankan.
- Gambar inline PNG dan JPEG hingga 8 MiB, sisi maksimal 8.192 piksel, hingga 12 juta piksel per gambar, total 32 juta piksel dan 128 gambar. Tabel dasar hingga 1.000 baris dan 64 kolom. Tabel ditampilkan sebagai teks sel dengan gulir horizontal.
- Tampilan Word mengikuti lebar layar. Format lanjutan, header, footer, rumus, objek mengambang, penomoran kompleks dan tata letak cetak dapat berbeda atau dilewati. Sampul Word memakai ikon dan judul. DOC biner memerlukan aplikasi eksternal yang cocok.
- OCR berlaku untuk foto baru. Penyuntingan isi PDF atau Word, akun dan sinkronisasi di luar cakupan. Berbagi salinan dan membuka dokumen melalui aplikasi lain sebagai penerima intent masuk masih di luar implementasi P0.

## Pemindai dan OCR v2.1

Di Beranda pilih **Pindai** dan ambil foto atau pilih beberapa JPG/PNG. Geser sudut, atur rotasi dan filter, lalu pilih **Terapkan & tinjau**. Untuk lembar campuran, tandai area tulisan tangan dan area yang perlu diabaikan pada pratinjau akhir. Atur halaman lain lewat ikon pengaturan pada kartu. Pilih kualitas sebelum memproses OCR. Tinjau dan koreksi kata atau baris sebelum menyimpan. Matikan OCR untuk PDF gambar. Hasil masuk ke koleksi lokal dan dapat dibuka, disalin atau dibagikan.

- Folder `lib/features/scanner` memuat ScannerCubit, editor, tinjauan dan ekspor. Kanal `baca/scanner` menggunakan intent Android untuk kamera, galeri, berbagi dan pemilih tujuan. Foto kerja berada di ruang privat tanpa backup. Batas per gambar 64 MiB dan 30.000 piksel per sisi, dengan subsampling sebelum decode. Hemat, Standar dan Tinggi menggunakan sisi panjang maksimum 1600, 2400 dan 3200 piksel serta JPEG 70, 85 dan 92. Deteksi awal tepi mengandalkan kontras kertas terang. Koreksi empat sudut tersedia jika latar kurang kontras.
- Pemrosesan Kotlin berjalan berurutan. [ExifInterface 1.4.1](https://developer.android.com/jetpack/androidx/releases/exifinterface) membaca orientasi. Raster JPEG baru tidak menyalin EXIF. [ML Kit Latin 16.0.1](https://developers.google.com/ml-kit/vision/text-recognition/v2/android) memakai artefak model bundel. Mode campuran menutupi area pada salinan kerja OCR cetak. Detektor tulisan tangan memakai proyeksi tinta pada kemiringan ?5? hingga 5?. Potongan dan kotak baris tetap sejajar sumbu gambar. Pada tulisan rapat, sambung, bergaris atau buram, periksa batas, pisahkan atau gabungkan baris dan koreksi teks.
- `tool/build.ps1` menjalankan `dart tool/trocr.dart` untuk menyiapkan [TrOCR small handwritten ONNX](https://huggingface.co/Xenova/trocr-small-handwritten/tree/9ef961fec33b56615026fbe77b9da68d6237cddb/onnx) sebelum build. Repositori konversi berlabel MIT. Encoder dan decoder kuantisasi sekitar 63 MB sebelum pengemasan. [ONNX Runtime Android 1.22.0](https://onnxruntime.ai/docs/get-started/with-java.html) memproses setiap baris secara lokal dengan padding persegi, normalisasi dari konfigurasi dan decoding greedy maksimal 96 token. Aset model, konfigurasi dan kosakata disiapkan di `android/app/src/main/assets/trocr/`, yang dikecualikan dari Git. Build langsung tanpa persiapan aset dapat menghasilkan kegagalan HTR. Jika gagal, periksa pesan di kartu, coba lagi, ketik manual atau ekspor gambar. Validasi lisensi redistribusi model asal, kesetaraan tokenizer dan akurasi terhadap model referensi masih tertunda.
- Penulis PDF Dart memakai font TrueType tertanam, Identity-H, ToUnicode dan mode teks 3. PDF memakai A4 atau 150 dpi. Setelah memeriksa jumlah halaman, aplikasi mengimpor file sementara lewat jalur SHA-256 yang sama dengan pembaca. Draf dipertahankan saat proses dibatalkan dalam sesi. Pemulihan draf setelah mulai ulang dan ekspor TXT merupakan P1.

### Pemeriksaan pemindaian

Jalankan `python tool/scan_fixtures.py assets/fonts/Inter.ttf` dengan Pillow, pypdfium2 dan Dart pada PATH. Argumen kedua opsional adalah path dart.exe. Fixture berada di `build/scan/`. Skrip memeriksa ekspor dengan transkripsi sintetis, termasuk koreksi kosong, urutan, posisi, ekstraksi dan kecocokan piksel. Uji detektor terpisah menggunakan `kotlinc android/app/src/main/kotlin/com/example/readlyynes/LineDetector.kt tool/LineDetectorTest.kt -include-runtime -d build/lines.jar` lalu `java -jar build/lines.jar`.

Gunakan emulator kosong untuk `tool/build.ps1 -Integration`. Tes pemindai membuat gambar sintetis di perangkat, memotong LUAR42, mengenali tiga kata, mengoreksi MERAPI17 menjadi MERAPI18, memindahkan halaman, dan membaca ulang kedua mode PDF. Lanjutkan dengan instalasi bersih dalam mode pesawat. Periksa kamera, izin ditolak, galeri, orientasi EXIF, filter, pencarian dan penyalinan pada Baca serta pembaca lain. Uji H01?H05 dengan catatan berizin termasuk Rute 18 menjadi Rute 19 dan formulir campuran. Uji pembatalan, ruang habis dan 10 foto 12 MP pada RAM 4 GB. Catat durasi, RAM puncak dan selisih ukuran APK.

Untuk H06 dan evaluasi cetak, jalankan `python tool/cer.py data.jsonl` di luar repositori dengan path skrip yang sesuai. Setiap baris berisi satu objek JSON dengan `engine`, `language`, `condition`, `reference`, `raw` dan `ms`. Gunakan transkripsi halaman lengkap sebelum koreksi, termasuk string kosong jika semua baris terlewat. Bandingkan ML Kit, model acuan dan model kuantisasi pada foto yang sama. Kelompokkan 10 halaman cetak (5 per bahasa) dan 30 foto catatan dari minimal 10 penulis (20 Indonesia, 10 Inggris) menurut tulisan lepas, sambung dan kondisi buram. Target CER awal 5% untuk cetak bersih dan 20% untuk tulisan lepas jelas per bahasa.

## Verifikasi

Untuk tes integrasi gunakan emulator Android khusus dengan pustaka kosong. Skrip meneruskan berkas sintetis melalui dart-define hanya saat pengujian.

```powershell
flutter devices
.\tool\build.ps1 -Integration -Device emulator-5554
```

Ganti nama perangkat dengan ID emulator. Tes integrasi membuka salinan PDF dan DOCX, memeriksa duplikasi, posisi, favorit, penanda, pembukaan ulang basis data serta penghapusan. Pemilih Android, gestur dan penghentian proses diuji secara manual. Fixture ada di `build/fixtures/` setelah menjalankan FixtureTest. Gunakan hanya berkas sintetis untuk pemeriksaan ini.

1. Aktifkan mode pesawat. Buka halaman.pdf, pilih halaman 17, cubit untuk memperbesar, pasang penanda. Periksa penolakan 0 dan 31. Tambahkan penanda kedua di halaman berbeda lalu kembali ke 17. Tutup aplikasi dan buka lewat kartu Lanjutkan membaca.
2. Pindahkan file asal dan periksa salinan. Impor ulang file identik dengan nama berbeda. Impor file berbeda dengan nama sama. Pastikan jumlah entri benar. Cari kata berulang, pindah hasil, lalu uji kata yang tidak ditemukan dan pindai.pdf.
3. Pada campuran.docx periksa judul, gaya teks, daftar, gambar dan tabel. Cari penelitian, gulir ke tengah, ubah ukuran dan sepia. Tutup, buka kembali dan periksa blok teratas. Uji juga tabel lebar serta perubahan orientasi pada dokumen lain.
4. Cari nama dengan variasi kapital, tambah favorit, lepas favorit, hapus satu penanda. Batalkan lalu setujui hapus salinan. Periksa file sumber tetap utuh.
5. Uji pembatalan impor, format salah, file rusak, file terkunci, ruang rendah dan salinan hilang. Uji DOC lama tanpa aplikasi pendukung dan pembatalan sebelum berbagi.
6. Periksa empat layar terhadap PNG pada 390 × 844 dp. Uji pula lebar 320, 600 dan 840 dp, tema gelap, TalkBack serta skala 150% dan 200%. Periksa warna PDF, tombol kembali saat memuat, gulir panjang.pdf dan 500 paragraf Word.
7. Di perangkat Android RAM 4 GB jalankan `flutter run --profile`. Catat median lima kali buka lokal hingga halaman atau blok pertama terlihat. Target PDF teks 10 MB maksimal 3 detik dan DOCX 2 MB maksimal 4 detik. Uji impor dan lanjut baca tanpa bantuan pada lima pengguna sesuai PRD.

## Status verifikasi di lingkungan pengerjaan

Uji Java parser dan kasus penolakan, pemeriksaan Dart mandiri serta pemeriksaan isi PDF sintetis sudah dijalankan. Akses cache Flutter dan Pub, Android SDK, dan jaringan dibatasi. Kompiler Kotlin dengan classpath parsial Android Studio tidak memiliki OpenableColumns dan LifecycleOwner. Dependensi dan font perlu disiapkan saat build. Analisis Flutter penuh, tes widget, integrasi, performa, perbandingan visual dan uji pengguna belum terverifikasi.


### Hasil verifikasi pemindai v2.1

- Dart 3.14.2 berhasil memformat berkas. Analisis mandiri model halaman, penulis PDF, skrip model dan pemeriksaan ekspor selesai tanpa temuan. Pemeriksaan regresi `tool/check.dart` lulus.
- Uji tiga halaman menggunakan font Vera lokal sebagai pengganti Inter dalam fixture. PDFium dan pypdf mengekstrak RINJANI39, MERAPI18 dengan Rute 19, lalu BROMO28. PDFium memverifikasi posisi karakter pertama, nol karakter pada PDF gambar dan kesamaan piksel kedua ekspor. Gambar asli tetap memperlihatkan MERAPI17 dan Rute 18. Uji memakai transkripsi sintetis.
- Kompilasi dan uji Kotlin mandiri LineDetector lulus untuk gambar kosong, garis horizontal, dua baris lurus serta kemiringan positif dan negatif. Uji hitungan CER dengan data buatan menghasilkan 6 kesalahan dari 10 karakter, termasuk satu halaman kosong.
- Lingkungan kerja menolak akses tulis ke lockfile Flutter dan akses cache Pub serta SDK Android. Unduhan model dari Hugging Face dan akses Maven gagal. Kompilasi Kotlin parsial belum menemukan ML Kit dan ONNX Runtime. APK v2.1 belum dihasilkan. Analisis Flutter penuh, tes widget, integrasi Android, izin kamera, pemasangan offline, pengukuran CER nyata, waktu, RAM dan ukuran APK masih tertunda. S01?S08 dan H01?H06 belum dinyatakan lulus.
