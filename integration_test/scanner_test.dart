import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:readlyynes/features/scanner/scan_page.dart';
import 'package:readlyynes/features/scanner/scanner_cubit.dart';
import 'package:readlyynes/library/local_repository.dart';

Future<ScanPage> fixture(Directory dir, String word, int variant) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  for (final entry in {word: 90.0, 'LUAR42': 480.0}.entries) {
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 84))
      ..pushStyle(ui.TextStyle(color: const ui.Color(0xff000000)))
      ..addText(entry.key);
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: 900));
    canvas.drawParagraph(paragraph, ui.Offset(80, entry.value));
    paragraph.dispose();
  }
  if (variant != 0) {
    // The shadow crosses the word and falls below the old global threshold.
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 1000, 640),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          const ui.Offset(200, 0),
          const ui.Offset(420, 0),
          const [ui.Color(0xaa000000), ui.Color(0x00000000)],
        ),
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(1000, 640);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  final file = File('${dir.path}/$word.png');
  await file.writeAsBytes(data!.buffer.asUint8List());
  return ScanPage(file.path, 1000, 640, [0, 0, 1, 0, 1, .6, 0, .6])
    ..shadowMode = variant == 0 ? ShadowMode.off : ShadowMode.auto;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('OCR cetak lokal, crop, koreksi, urutan dan PDF gambar', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await pdfrxFlutterInitialize();
      final repo = LocalRepository();
      await repo.init();
      expect(await repo.list(), isEmpty, reason: 'Gunakan emulator uji kosong');
      final scan = ScannerCubit(repo);
      final dir = await Directory.systemTemp.createTemp('ocr');
      try {
        for (final (variant, word) in [
          'MERAPI17',
          'BROMO28',
          'RINJANI39',
        ].indexed) {
          final page = await fixture(dir, word, variant);
          scan.pages.add(page);
          await scan.read(page);
          expect(page.binaryRaster, isTrue);
          final bytes = await File(page.raster!).readAsBytes();
          final codec = await ui.instantiateImageCodec(bytes);
          final frame = await codec.getNextFrame();
          final rgba = (await frame.image.toByteData())!.buffer.asUint8List();
          var black = 0;
          for (int i = 0; i < rgba.length; i += 4) {
            final v = rgba[i];
            if ((v != 0 && v != 255) ||
                rgba[i + 1] != v ||
                rgba[i + 2] != v ||
                rgba[i + 3] != 255) {
              fail('Piksel nonbiner pada indeks $i');
            }
            if (v == 0) black++;
          }
          expect(black, inExclusiveRange(0, rgba.length ~/ 4));
          frame.image.dispose();
          codec.dispose();
          expect(page.text, word);
          page.parts.single.confirmed = true;
        }
        scan.pages.first.parts.single.correction = 'MERAPI18';
        scan.move(2, 0);
        for (final enabled in [true, false]) {
          scan.enabled = enabled;
          final book = await scan.export('uji.pdf');
          final pdf = await PdfDocument.openFile(book.path);
          try {
            expect(pdf.pages, hasLength(3));
            for (final (i, page) in pdf.pages.indexed) {
              final text = (await page.loadStructuredText(ensureLoaded: true))
                  .fullText
                  .trim();
              expect(
                text,
                enabled ? ['RINJANI39', 'MERAPI18', 'BROMO28'][i] : '',
              );
            }
          } finally {
            await pdf.dispose();
            await repo.delete(book);
          }
        }
      } finally {
        await scan.close();
        await dir.delete(recursive: true);
        await repo.db.close();
      }
    });
  });
}
