import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readlyynes/features/scanner/editor.dart';
import 'package:readlyynes/features/scanner/pdf_export_service.dart';
import 'package:readlyynes/features/scanner/review.dart';
import 'package:readlyynes/features/scanner/scan_page.dart';
import 'package:readlyynes/features/scanner/scanner_cubit.dart';
import 'package:readlyynes/features/scanner/scanner_screen.dart';
import 'package:readlyynes/library/repository.dart';

class _Library extends Fake implements Repository {}

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

ScanPage page(String source) =>
    ScanPage(source, 200, 200, [0, 0, 1, 0, 1, 1, 0, 1])
      ..preview = source
      ..workingSource = source
      ..w = 200
      ..h = 200
      ..raster = source;

Future<Directory> _tempImages(List<String> names) async {
  final dir = await Directory.systemTemp.createTemp('baca_scan_test');
  for (final name in names) {
    await File('${dir.path}/$name.png').writeAsBytes(base64Decode(_png1x1));
  }
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late ScannerCubit scanner;
  late List<MethodCall> calls;
  setUp(() {
    scanner = ScannerCubit(_Library());
    calls = [];
    messenger.setMockMethodCallHandler(scannerChannel, (call) async {
      calls.add(call);
      if (call.method == 'camera') throw PlatformException(code: 'picker');
      if (call.method == 'process') {
        final args = call.arguments as Map;
        return {
          'path': args['source'],
          'workingSource': args['source'],
          'w': 200,
          'h': 200,
          'appliedShadowMode': args['shadowMode'] ?? 0,
          'fallbackApplied': false,
          'riskRegions': const [],
          'pageId': args['pageId'] ?? '',
          'revision': args['revision'] ?? 0,
        };
      }
      if (call.method != 'recognize') return null;
      return switch (call.arguments['action']) {
        'print' => [
          {
            'text': 'Judul',
            'box': [0, 0, 60, 20],
            'block': 0,
            'line': 0,
          },
          {
            'text': 'Duplikat',
            'box': [20, 50, 80, 70],
            'block': 0,
            'line': 1,
          },
        ],
        'detect' => [
          [20, 50, 80, 70],
        ],
        'line' => 'Rute 18',
        _ => throw StateError('Unknown action'),
      };
    });
  });
  tearDown(() async {
    if (!scanner.isClosed) await scanner.close();
    messenger.setMockMethodCallHandler(scannerChannel, null);
  });

  test('Default shadow mode mengikuti gerbang rilis (Mati)', () {
    final p = page('default');
    expect(defaultShadowMode, ShadowMode.off);
    expect(p.shadowMode, ShadowMode.off);
  });

  test(
    'Campuran menutupi area tangan dan mempertahankan koreksi saat dipindah',
    () async {
      final p = page('a')
        ..mode = ScanMode.mixed
        ..hands.add(const Box(10, 40, 90, 80));
      scanner.pages.addAll([p, page('b')]);
      await scanner.read(p);
      final printCall = calls.firstWhere((c) => c.method == 'recognize');
      expect(printCall.arguments['areas'], [
        [10.0, 40.0, 90.0, 80.0],
      ]);
      expect(printCall.arguments['shadowMode'], ShadowMode.off.code);
      expect(p.text, 'Judul\nRute 18');
      p.parts.last.correction = 'Rute 19';
      scanner.move(0, 1);
      expect(scanner.pages.last.text, 'Judul\nRute 19');
      p.parts.last.correction = '';
      expect(p.text, 'Judul');
      scanner.qualityChanged(Quality.high);
      expect(p.parts, isEmpty);
      expect(p.raster, isNull);
    },
  );

  test('A08: Beralih Kuat -> Mati setelah OCR lalu susun ulang tidak mengembalikan hasil lama', () async {
    final p1 = page('p1')..shadowMode = ShadowMode.strong;
    final p2 = page('p2')..shadowMode = ShadowMode.off;
    scanner.pages.addAll([p1, p2]);

    // 1) OCR awal dengan mode Kuat menghasilkan teks lama + bendera review.
    messenger.setMockMethodCallHandler(scannerChannel, (call) async {
      calls.add(call);
      if (call.method == 'process') {
        final args = call.arguments as Map;
        return {
          'path': args['source'],
          'workingSource': args['source'],
          'w': 800,
          'h': 400,
          'appliedShadowMode': args['shadowMode'],
          'fallbackApplied': false,
          'riskRegions': const [],
          'pageId': args['pageId'],
          'revision': args['revision'],
        };
      }
      if (call.method == 'recognize') {
        final sm = call.arguments['shadowMode'] as int;
        return [
          {
            'text': sm == ShadowMode.strong.code ? 'LAMA_KUAT' : 'BARU_MATI',
            'box': [80, 100, 390, 154],
            'block': 0,
            'line': 0,
            'needsReview': false,
          },
        ];
      }
      return null;
    });

    await scanner.read(p1);
    expect(p1.text, 'LAMA_KUAT');

    // 2) Beralih dari Kuat ke Mati -> menginvalidasi hasil & revisi naik!
    final oldRev = p1.revision;
    scanner.setShadowMode(p1, ShadowMode.off);
    expect(p1.shadowMode, ShadowMode.off);
    expect(p1.revision, greaterThan(oldRev));
    expect(p1.parts, isEmpty);
    expect(p1.status, Recognition.pending);

    // 3) Susun ulang halaman (p1 pindah ke indeks 1) lalu OCR ulang.
    scanner.move(0, 1);
    expect(scanner.pages[1], same(p1));
    await scanner.read(p1);
    expect(p1.text, 'BARU_MATI');
    expect(p1.text.contains('LAMA_KUAT'), isFalse);

    // 4) Pastikan mode Mati dikirim sebagai shadowMode = 0 ke process & recognize.
    final lastProcess = calls.lastWhere((c) => c.method == 'process');
    final lastRecognize = calls.lastWhere((c) => c.method == 'recognize');
    expect(lastProcess.arguments['shadowMode'], 0);
    expect(lastRecognize.arguments['shadowMode'], 0);

    // 5) Koordinat PDF untuk halaman yang disusun ulang tetap tepat.
    final mapped = Placement(800, 400, true).map(p1.parts.single.box);
    expect((mapped.left - 84.189).abs(), lessThan(0.01));
    expect((mapped.top - 346.048).abs(), lessThan(0.05));
  });

  test(
    'A09: Pembatalan mengirim sinyal cancel ke native dan mempertahankan draf',
    () async {
      final p = page('x');
      scanner.pages.add(p);
      scanner.cancelled = false;
      final started = Completer<void>(), finish = Completer<void>();
      messenger.setMockMethodCallHandler(scannerChannel, (call) async {
        calls.add(call);
        if (call.method != 'recognize') return null;
        started.complete();
        await finish.future;
        return [];
      });
      final future = scanner.read(p);
      await started.future;
      scanner.cancel();
      expect(calls.any((c) => c.method == 'cancel'), isTrue);
      finish.complete();
      await expectLater(future, throwsA(isA<Cancelled>()));
      expect(p.status, Recognition.pending);
      expect(scanner.pages, contains(p));
    },
  );

  test(
    'Hasil terlambat dibuang setelah revisi berubah (ID & revisi)',
    () async {
      final p = page('rev_check')..raster = null;
      final started = Completer<void>(), finish = Completer<void>();
      messenger.setMockMethodCallHandler(scannerChannel, (call) async {
        if (call.method == 'process') {
          started.complete();
          await finish.future;
          return {
            'path': 'stale.jpg',
            'workingSource': 'stale_work.jpg',
            'w': 200,
            'h': 200,
            'pageId': p.id,
            'revision': 0,
          };
        }
        return null;
      });
      final future = scanner.processor.render(p, Quality.standard);
      await started.future;
      p.invalidate(image: true);
      finish.complete();
      await future;
      expect(p.raster, isNull);
    },
  );

  testWidgets('Kamera ditolak menawarkan galeri', (tester) async {
    await tester.pumpWidget(MaterialApp(home: ScannerScreen(scanner)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kamera'));
    await tester.pumpAndSettle();
    expect(find.text('Kamera tidak tersedia'), findsOneWidget);
    await tester.tap(find.text('Galeri').last);
    await tester.pumpAndSettle();
    expect(calls.last.method, 'gallery');
  });

  testWidgets(
    'ScanEditor menampilkan Periksa tepi kertas, kontrol Kurangi bayangan, bandingkan sumber, dan area kurang jelas',
    (tester) async {
      final temp = await tester.runAsync(() => _tempImages(['doc', 'bg']));
      addTearDown(() => temp!.delete(recursive: true));
      final imgPath = '${temp!.path}/doc.png';
      final p = ScanPage(imgPath, 400, 300, [0, 0, 1, 0, 1, 1, 0, 1])
        ..preview = imgPath
        ..cornersAmbiguous = true
        ..boundaryHint = 'Periksa tepi kertas'
        ..debugLayers = DebugLayers(polygon: '${temp.path}/bg.png');

      messenger.setMockMethodCallHandler(scannerChannel, (call) async {
        calls.add(call);
        if (call.method == 'process') {
          final args = call.arguments as Map;
          return {
            'path': imgPath,
            'workingSource': imgPath,
            'w': 400,
            'h': 300,
            'appliedShadowMode': args['shadowMode'] ?? 0,
            'fallbackApplied': args['shadowMode'] == ShadowMode.strong.code,
            'riskRegions': [
              {
                'box': [40, 40, 160, 120],
                'reason': 'dark',
              },
            ],
            'debugBackground': '${temp.path}/bg.png',
            'pageId': args['pageId'],
            'revision': args['revision'],
          };
        }
        return null;
      });

      await tester.pumpWidget(MaterialApp(home: ScanEditor(p, scanner)));
      await tester.pumpAndSettle();

      // Langkah 2: Pesan ambiguitas tepi kertas + kontrol bayangan tersedia.
      expect(find.text('Periksa tepi kertas'), findsOneWidget);
      expect(find.text('Kurangi bayangan'), findsOneWidget);
      expect(find.text('Mati'), findsOneWidget);
      expect(find.text('Otomatis'), findsOneWidget);
      expect(find.text('Ringan'), findsOneWidget);
      expect(find.text('Kuat'), findsOneWidget);

      // Terapkan & tinjau -> masuk pratinjau.
      await tester.tap(find.text('Terapkan & tinjau'));
      await tester.pumpAndSettle();

      // Peringatan area kurang jelas + Perbesar + Foto ulang + Lihat sumber + Pulihkan sumber.
      expect(find.text('Tulisan di bagian ini kurang jelas'), findsOneWidget);
      expect(find.text('Perbesar'), findsOneWidget);
      expect(find.text('Foto ulang'), findsOneWidget);
      expect(find.text('Lihat sumber'), findsOneWidget);
      expect(find.text('Pulihkan sumber'), findsOneWidget);

      // Aktifkan perbandingan sebelum/sesudah (Lihat sumber).
      await tester.tap(find.text('Lihat sumber'));
      await tester.pumpAndSettle();
      expect(find.text('Sumber asli (setelah crop)'), findsOneWidget);

      // Pilih Kuat -> memicu fallback banner & reuseWorking.
      await tester.tap(find.text('Kuat'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Goresan tipis dipulihkan'), findsOneWidget);

      // Pulihkan sumber -> kembali ke Mati (shadowMode = 0).
      await tester.tap(find.text('Pulihkan sumber'));
      await tester.pumpAndSettle();
      final lastProcess = calls.lastWhere((c) => c.method == 'process');
      expect(lastProcess.arguments['shadowMode'], 0);
      expect(lastProcess.arguments['binary'], isTrue);
      expect(find.text('Abu-abu'), findsNothing);
    },
  );

  testWidgets('Pulihkan tulisan mengunci kotak dan dapat diurungkan', (
    tester,
  ) async {
    final temp = await tester.runAsync(() => _tempImages(['lock']));
    addTearDown(() => temp!.delete(recursive: true));
    final original = page('${temp!.path}/lock.png');
    await tester.pumpWidget(MaterialApp(home: ScanEditor(original, scanner)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pulihkan tulisan'));
    await tester.pumpAndSettle();
    final canvas = find.byKey(const ValueKey('scanner-page-canvas'));
    final origin = tester.getCenter(canvas) - const Offset(50, 35);
    await tester.dragFrom(origin, const Offset(90, 60));
    await tester.pumpAndSettle();
    expect(find.text('Hasil'), findsOneWidget);
    await tester.tap(find.text('Gunakan area asli'));
    await tester.pumpAndSettle();
    final locks =
        calls.lastWhere((c) => c.method == 'process').arguments['locked']
            as List;
    expect(locks, hasLength(1));
    expect(locks.single, everyElement(inInclusiveRange(0.0, 1.0)));
    expect(original.locked, isEmpty);
    await tester.ensureVisible(find.text('Kuat'));
    await tester.tap(find.text('Kuat'));
    await tester.pumpAndSettle();
    expect(
      calls.lastWhere((c) => c.method == 'process').arguments['locked'],
      locks,
    );
    await tester.ensureVisible(find.text('Urungkan'));
    await tester.tap(find.text('Urungkan'));
    await tester.pumpAndSettle();
    expect(
      calls.lastWhere((c) => c.method == 'process').arguments['locked'],
      isEmpty,
    );
  });

  testWidgets(
    'ReviewPage menampilkan crop kata cetak, status Perlu diperiksa, dan hapus hasil palsu tanpa hapus foto',
    (tester) async {
      final temp = await tester.runAsync(() => _tempImages(['rev']));
      addTearDown(() => temp!.delete(recursive: true));
      final imgPath = '${temp!.path}/rev.png';
      final p = page(imgPath)
        ..riskRegions = [const RiskRegion(Box(10, 10, 80, 40), 'glare')]
        ..parts = [
          Segment(
            const Box(10, 10, 120, 40),
            '10.0.0.0/24',
            needsReview: true,
            note: 'Periksa teks (alternatif: 10000/24)',
          ),
          Segment(const Box(150, 10, 165, 40), '|'),
        ];

      await tester.pumpWidget(MaterialApp(home: ReviewPage(p, 1)));
      await tester.pumpAndSettle();

      expect(find.text('Tulisan di bagian ini kurang jelas'), findsOneWidget);
      expect(find.textContaining('Perlu diperiksa'), findsOneWidget);
      expect(find.text('Hapus hasil'), findsNWidgets(2));
      expect(p.text, '10.0.0.0/24 |');

      // Hapus hasil palsu '|' pada kata ke-2 tanpa mengubah file gambar!
      await tester.tap(find.text('Hapus hasil').last);
      await tester.pumpAndSettle();
      expect(p.parts[1].skipped, isTrue);
      expect(p.text, '10.0.0.0/24');
      expect(File(p.raster!).existsSync(), isTrue);

      // Konfirmasi kata ke-1.
      await tester.tap(find.text('Konfirmasi'));
      await tester.pumpAndSettle();
      expect(p.parts[0].confirmed, isTrue);
      expect(p.parts[0].pending, isFalse);
    },
  );

  testWidgets('Urutan, OCR mati dan persetujuan ekspor parsial', (
    tester,
  ) async {
    final temp = await tester.runAsync(() => _tempImages(['a', 'b']));
    addTearDown(() => temp!.delete(recursive: true));
    final first = page('${temp!.path}/a.png'),
        second = page('${temp.path}/b.png');
    scanner.pages.addAll([first, second]);
    await tester.pumpWidget(MaterialApp(home: ScannerScreen(scanner)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Turun').first);
    await tester.pumpAndSettle();
    expect(scanner.pages.first, second);
    await tester.tap(find.text('Kenali teks (OCR)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pratinjau PDF'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'recognize'), isEmpty);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    second.status = Recognition.empty;
    await tester.tap(find.text('Kenali teks (OCR)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Proses OCR & tinjau'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simpan PDF'));
    await tester.pumpAndSettle();
    expect(find.text('Lanjutkan ekspor?'), findsOneWidget);
    expect(calls.where((c) => c.method == 'temp'), isEmpty);
  });
}
