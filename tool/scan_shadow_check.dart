import 'dart:convert';
import 'dart:io';

import 'package:readlyynes/features/scanner/pdf_export_service.dart';
import 'package:readlyynes/features/scanner/scan_page.dart';

void main() {
  // 1) Release gate: default shadow mode is Mati (ShadowMode.off) per PRD §6.
  assert(defaultShadowMode == ShadowMode.off);
  assert(ShadowMode.fromCode(0) == ShadowMode.off);
  assert(ShadowMode.fromCode(1) == ShadowMode.auto);
  assert(ShadowMode.fromCode(2) == ShadowMode.light);
  assert(ShadowMode.fromCode(3) == ShadowMode.strong);
  assert(ShadowMode.fromCode(99) == ShadowMode.off);

  // 2) Printed word review, conflict note, and deleting false detections without altering pixels (B05, B06, §3.5).
  final p1 = ScanPage('p1.jpg', 800, 400, [0, 0, 1, 0, 1, 1, 0, 1])
    ..preview = 'p1.jpg'
    ..workingSource = 'work_p1.jpg'
    ..raster = 'page_p1.jpg'
    ..w = 800
    ..h = 400;
  assert(p1.shadowMode == ShadowMode.off);

  final wordGood = Segment(
    const Box(80, 100, 390, 154),
    '10.0.0.0/24',
    needsReview: true,
    note: 'Periksa teks (alternatif: 10000/24)',
  );
  final wordFake = Segment(const Box(420, 100, 440, 154), '|');
  p1.parts = [wordGood, wordFake];
  assert(wordGood.pending);
  assert(p1.finalText == '|');
  assert(!wordFake.pending);
  assert(p1.text == '10.0.0.0/24 |');

  // Delete false printed OCR character '|' without touching photo pixels.
  wordFake.skipped = true;
  assert(p1.text == '10.0.0.0/24');
  wordGood.confirmed = true;
  assert(!wordGood.pending);
  assert(p1.finalText == '10.0.0.0/24');

  // 3) Risk regions (B05, A07).
  final risk = RiskRegion.fromMap({
    'box': [40, 40, 160, 120],
    'reason': 'glare',
  });
  p1.riskRegions = [risk];
  assert(p1.hasRisk);
  assert(risk.label.contains('Pantulan'));

  // 4) A08: Switching Kuat -> Mati increments revision, clears stale OCR, keeps workingSource when requested.
  p1.shadowMode = ShadowMode.strong;
  final revBefore = p1.revision;
  p1.shadowMode = ShadowMode.off;
  p1.invalidate(image: true, keepWorking: true);
  assert(p1.revision == revBefore + 1);
  assert(p1.parts.isEmpty);
  assert(p1.status == Recognition.pending);
  assert(p1.raster == null);
  assert(p1.workingSource == 'work_p1.jpg');

  // Full invalidation drops workingSource as well.
  p1.invalidate(image: true);
  assert(p1.workingSource == null);

  final original = ScanPage('page', 400, 400, [])
    ..w = 400
    ..h = 400
    ..status = Recognition.ready
    ..parts = [
      Segment(const Box(40, 20, 100, 40), 'outside'),
      Segment(const Box(40, 200, 80, 220), 'old'),
      Segment(const Box(90, 200, 120, 220), 'raw')
        ..correction = 'confirmed'
        ..confirmed = true,
    ];
  final edited = ScanPage('page', 400, 400, [])
    ..w = 800
    ..h = 800
    ..locked.add(const Box(.10, .51, .20, .56));
  assert(edited.inheritReview(original));
  assert(edited.recognitionBands.single.top > 300);
  final merged = edited.mergeRecognized([
    Segment(const Box(80, 400, 160, 440), 'new'),
    Segment(const Box(180, 400, 240, 440), 'duplicate'),
  ]);
  assert(merged.map((s) => s.text).join(' ') == 'outside new confirmed');
  assert(merged.first.box.left == 80 && edited.recognitionBands.isEmpty);
  edited.invalidate(image: true);
  assert(edited.lockValues.single.first == .10);
  edited.turns = 1;
  assert(!edited.inheritReview(original));

  // 5) Export PDF with skipped false word excluded & reordered pages preserving exact coordinates.
  final dir = Directory('build/scan_shadow_test')..createSync(recursive: true);
  try {
    final rgb = List<int>.generate(9 * 9 * 3, (i) => i ~/ 3 == 40 ? 178 : 190);
    final flate = File('${dir.path}/locked.zlib')
      ..writeAsBytesSync(zlib.encode(rgb));
    final locked = ScanPage('test', 9, 9, [])
      ..w = 9
      ..h = 9
      ..raster = 'preview.png'
      ..rgb = flate.path;
    final imagePdf = File('${dir.path}/image.pdf');
    const PdfExportService().write(imagePdf.path, [locked], false, null);
    final bytes = imagePdf.readAsBytesSync();
    final pdf = latin1.decode(bytes);
    final filter = pdf.indexOf('/Filter /FlateDecode');
    assert(filter != -1);
    final start = pdf.indexOf('stream\n', filter) + 7;
    final restored = zlib.decode(
      bytes.sublist(start, start + flate.lengthSync()),
    );
    assert(restored.join(',') == rgb.join(','));

    // 9 pixels per row need two bytes, with no carry between scan lines.
    final packed = <int>[
      for (int y = 0; y < 9; y++) ...[y == 4 ? 0xf7 : 0xff, 0x80],
    ];
    flate.writeAsBytesSync(zlib.encode(packed));
    locked.binaryRaster = true;
    const PdfExportService().write(imagePdf.path, [locked], false, null);
    final bwBytes = imagePdf.readAsBytesSync();
    final bwPdf = latin1.decode(bwBytes);
    assert(
      bwPdf.contains('/DeviceGray /BitsPerComponent 1 /Interpolate false'),
    );
    assert(!bwPdf.contains('/DCTDecode'));
    final bwStart =
        bwPdf.indexOf('stream\n', bwPdf.indexOf('/Filter /FlateDecode')) + 7;
    final pixels = zlib.decode(
      bwBytes.sublist(bwStart, bwStart + flate.lengthSync()),
    );
    assert(pixels.join(',') == packed.join(','));

    final fontFile = File(r'C:\Windows\Fonts\arial.ttf');
    if (fontFile.existsSync()) {
      final img1 = File('${dir.path}/p1.jpg')
        ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);
      final img2 = File('${dir.path}/p2.jpg')
        ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);

      final a = ScanPage(img1.path, 800, 400, [0, 0, 1, 0, 1, 1, 0, 1])
        ..w = 800
        ..h = 400
        ..raster = img1.path
        ..parts = [
          Segment(const Box(80, 100, 390, 154), 'SUBNET10'),
          Segment(const Box(1, 1, 31, 30), 'KONFLIK', needsReview: true),
          Segment(const Box(420, 100, 440, 154), 'PALSU')..skipped = true,
        ];
      final b = ScanPage(img2.path, 800, 400, [0, 0, 1, 0, 1, 1, 0, 1])
        ..w = 800
        ..h = 400
        ..raster = img2.path
        ..parts = [Segment(const Box(80, 100, 390, 154), 'HALAMAN2')];

      final pages = [b, a]; // Reordered!
      final pdfPath = '${dir.path}/out.pdf';
      const PdfExportService().write(
        pdfPath,
        pages,
        true,
        fontFile.readAsBytesSync(),
      );
      final rawPdf = latin1.decode(File(pdfPath).readAsBytesSync());
      assert(rawPdf.contains('%PDF-1.7'));
      // Verify text rendering mode 3 (invisible searchable layer) is written for valid words.
      assert(rawPdf.contains('3 Tr'));
      // Verify skipped 'PALSU' produced zero overlay (only 2 BT..ET blocks total: HALAMAN2 and SUBNET10).
      final btCount = RegExp(r'\bBT /F 1 Tf 3 Tr\b').allMatches(rawPdf).length;
      assert(btCount == 2, 'Expected 2 text overlays, got $btCount');
    }
  } finally {
    dir.deleteSync(recursive: true);
  }

  stdout.writeln(
    'OK: 1-bit PDF, recovery, lossless RGB, pending text, ShadowMode release gate, printed skip/confirm, A08 invalidation, RiskRegion, PDF overlay verified.',
  );
}
