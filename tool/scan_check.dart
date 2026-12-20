import 'dart:io';

import '../lib/features/scanner/scan_page.dart';
import '../lib/features/scanner/pdf_export_service.dart';

void main(List<String> args) {
  final dir = Directory('build/scan')..createSync(recursive: true);
  final pages = <ScanPage>[];
  for (final word in ['MERAPI17', 'BROMO28', 'RINJANI39']) {
    final path = '${dir.path}/$word.jpg';
    final p = ScanPage(path, 800, 400, [])
      ..w = 800
      ..h = 400
      ..raster = path;
    p.parts.add(Segment(const Box(80, 100, 390, 154), word));
    pages.add(p);
  }
  final page = pages.first;
  page.parts.first.correction = 'MERAPI18';
  page.parts.add(
    Segment(const Box(80, 220, 310, 260), 'Rute 18', hand: true)
      ..confirmed = true
      ..correction = 'Rute 19',
  );
  page.parts.add(
    Segment(const Box(100, 280, 300, 315), 'LAMA')..correction = '',
  );
  assert(page.text == 'MERAPI18\nRute 19');
  pages.insert(0, pages.removeLast());
  assert(pages[1].text == page.text);
  final box = Placement(800, 400, true).map(page.parts.first.box);
  assert(
    (box.left - 84.189).abs() < .001 && (box.top - 346.048675).abs() < .01,
  );
  const writer = PdfExportService();
  writer.write(
    '${dir.path}/text.pdf',
    pages,
    true,
    File(args.single).readAsBytesSync(),
  );
  writer.write('${dir.path}/image.pdf', pages, true, null);
  page.split(1, .5);
  assert(!page.text.contains('Rute'));
  page.merge(1);
  assert(page.parts[1].box.height == 40);
  page.invalidate(image: true);
  assert(page.parts.isEmpty && page.raster == null && page.revision == 1);
}
