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
- Tidak ada penyuntingan, OCR, akun, sinkronisasi atau data contoh di aplikasi. Berbagi salinan dan membuka dokumen melalui aplikasi lain sebagai penerima intent masuk masih di luar implementasi P0.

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

Uji Java parser dan kasus penolakan, pemeriksaan Dart mandiri serta pemeriksaan isi PDF sintetis sudah dijalankan. Akses cache Flutter dan Pub, Android SDK, dan jaringan dibatasi. Kompiler Kotlin dengan classpath parsial Android Studio tidak memiliki OpenableColumns dan LifecycleOwner. Dependensi belum terselesaikan, pubspec.lock masih dari template, font belum terunduh, dan APK belum dihasilkan. Analisis Flutter penuh, tes widget, integrasi, performa, perbandingan visual dan uji pengguna belum terverifikasi.
