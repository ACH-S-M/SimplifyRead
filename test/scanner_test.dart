import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readlyynes/features/scanner/scan_page.dart';
import 'package:readlyynes/features/scanner/scanner_cubit.dart';
import 'package:readlyynes/features/scanner/scanner_screen.dart';
import 'package:readlyynes/library/repository.dart';

class _Library extends Fake implements Repository {}

ScanPage page(String source) =>
    ScanPage(source, 200, 200, [0, 0, 1, 0, 1, 1, 0, 1])
      ..preview = source
      ..w = 200
      ..h = 200
      ..raster = source;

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
  test(
    'Campuran menutupi area tangan dan mempertahankan koreksi saat dipindah',
    () async {
      final p = page('a')
        ..mode = ScanMode.mixed
        ..hands.add(const Box(10, 40, 90, 80));
      scanner.pages.addAll([p, page('b')]);
      await scanner.read(p);
      expect(calls.first.arguments['areas'], [
        [10.0, 40.0, 90.0, 80.0],
      ]);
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
  test('Hasil terlambat dibuang setelah batal atau revisi berubah', () async {
    for (final cancel in [true, false]) {
      final p = page('x');
      scanner.pages.add(p);
      scanner.cancelled = false;
      final started = Completer<void>(), finish = Completer<void>();
      messenger.setMockMethodCallHandler(scannerChannel, (call) async {
        if (call.method != 'recognize') return null;
        started.complete();
        await finish.future;
        return [];
      });
      final future = scanner.read(p);
      await started.future;
      if (cancel) {
        scanner.cancel();
      } else {
        p.invalidate();
      }
      finish.complete();
      await expectLater(future, throwsA(isA<Cancelled>()));
      expect(p.status, Recognition.pending);
    }
  });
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
  testWidgets('Urutan, OCR mati dan persetujuan ekspor parsial', (
    tester,
  ) async {
    final temp = await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp();
      for (final name in ['a', 'b']) {
        await File('${dir.path}/$name.png').writeAsBytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          ),
        );
      }
      return dir;
    });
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
