import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:readlyynes/features/scanner/scan_page.dart';
import 'package:readlyynes/features/scanner/scanner_cubit.dart';
import 'package:readlyynes/library/local_repository.dart';

Future<ScanPage> fixture(Directory dir, String word) async {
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
  final picture = recorder.endRecording();
  final image = await picture.toImage(1000, 640);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  final file = File('${dir.path}/$word.png');
  await file.writeAsBytes(data!.buffer.asUint8List());
  return ScanPage(file.path, 1000, 640, [0, 0, 1, 0, 1, .6, 0, .6]);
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
        for (final word in ['MERAPI17', 'BROMO28', 'RINJANI39']) {
          final page = await fixture(dir, word);
          scan.pages.add(page);
          await scan.read(page);
          expect(page.text, word);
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
