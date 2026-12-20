import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'scan_page.dart';

String _n(num number) => number.toStringAsFixed(5);
String _hex(int code) => code.toRadixString(16).padLeft(4, '0');

class Placement {
  Placement(int w, int h, bool a4)
    : width = a4 ? (w > h ? 841.89 : 595.28) : w * .48,
      height = a4 ? (w > h ? 595.28 : 841.89) : h * .48 {
    scale = min(width / w, height / h);
    dx = (width - w * scale) / 2;
    dy = (height - h * scale) / 2;
  }
  final double width, height;
  late final double scale, dx, dy;
  Box map(Box box) => Box(
    dx + box.left * scale,
    height - dy - box.bottom * scale,
    dx + box.right * scale,
    height - dy - box.top * scale,
  );
}

// Embedded TrueType, Identity-H. Each used Unicode scalar has a distinct CID.
class _Font {
  _Font(this.bytes) {
    for (int i = 0; i < u16(4); i++) {
      final start = 12 + i * 16;
      tables[ascii.decode(bytes.sublist(start, start + 4))] = data.getUint32(
        start + 8,
      );
    }
    final cmap = tables['cmap']!;
    for (int i = 0; i < u16(cmap + 2); i++) {
      final sub = cmap + data.getUint32(cmap + 8 + i * 8);
      if (u16(sub) == 4) {
        format4 = sub;
        break;
      }
    }
    units = u16(tables['head']! + 18);
  }
  final Uint8List bytes;
  late final data = ByteData.sublistView(bytes);
  final tables = <String, int>{};
  late final int format4, units;
  final ids = <int, int>{};
  final widths = <int>[0], glyphs = <int>[0];
  int u16(int index) => data.getUint16(index);
  int metric(int offset) =>
      (data.getInt16(tables['hhea']! + offset) * 1000 / units).round();
  int glyph(int code) {
    final n = u16(format4 + 6) ~/ 2;
    for (int i = 0; i < n; i++) {
      final end = format4 + 14 + 2 * i;
      if (code > u16(end)) continue;
      final start = u16(end + 2 + 2 * n);
      if (code < start) break;
      final delta = u16(end + 2 + 4 * n);
      final offset = end + 2 + 6 * n;
      if (u16(offset) == 0) return (code + delta) & 65535;
      final g = u16(offset + u16(offset) + 2 * (code - start));
      return g == 0 ? 0 : (g + delta) & 65535;
    }
    return 0;
  }

  int cid(int code) => ids.putIfAbsent(code, () {
    final g = glyph(code);
    final index = min(g, u16(tables['hhea']! + 34) - 1);
    final width = (u16(tables['hmtx']! + 4 * index) * 1000 / units).round();
    widths.add(width);
    glyphs.add(g);
    return glyphs.length - 1;
  });
  String get unicode {
    final map = StringBuffer(
      '/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n'
      '/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n'
      '/CMapName /Baca def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n',
    );
    final codes = ids.keys.toList();
    for (int start = 0; start < codes.length; start += 100) {
      final count = min(100, codes.length - start);
      map.writeln('$count beginbfchar');
      for (final code in codes.getRange(start, start + count)) {
        final utf16 = String.fromCharCode(code).codeUnits.map(_hex).join();
        map.writeln('<${_hex(ids[code]!)}> <$utf16>');
      }
      map.writeln('endbfchar');
    }
    return '$map\nendcmap\nCMapName currentdict /CMap defineresource pop\nend end';
  }

  String overlay(Segment part, Box box, bool space) {
    final codes = part.text.runes.map(cid).toList();
    final advance = codes.fold<int>(0, (sum, c) => sum + widths[c]);
    if (advance == 0) return '';
    final ascent = metric(4), descent = metric(6);
    final sy = box.height * 1000 / (ascent - descent);
    final sx = box.width * 1000 / advance;
    final baseline = box.top - descent * sy / 1000;
    if (space) codes.add(cid(32));
    return 'BT /F 1 Tf 3 Tr ${_n(sx)} 0 0 ${_n(sy)} ${_n(box.left)} ${_n(baseline)} Tm <${codes.map(_hex).join()}> Tj ET';
  }
}

class PdfExportService {
  const PdfExportService();
  // Run on a worker isolate. Keep only one compressed raster in memory.
  void write(String path, List<ScanPage> pages, bool a4, Uint8List? fontBytes) {
    if (pages.isEmpty) throw ArgumentError('Draf kosong');
    final font = fontBytes == null ? null : _Font(fontBytes);
    final file = File(path).openSync(mode: FileMode.write);
    final offsets = <int>[0];
    void line(String text) => file.writeStringSync('$text\n');
    void object(String body, [List<int>? stream]) {
      final id = offsets.length;
      offsets.add(file.positionSync());
      line('$id 0 obj');
      if (stream == null) {
        line(body);
      } else {
        line('<< $body /Length ${stream.length} >>\nstream');
        file.writeFromSync(stream);
        line('\nendstream');
      }
      line('endobj');
    }

    try {
      line('%PDF-1.7');
      final firstFont = 3 + pages.length * 3;
      final kids = List.generate(
        pages.length,
        (i) => '${3 + 3 * i} 0 R',
      ).join(' ');
      object('<< /Type /Catalog /Pages 2 0 R >>');
      object('<< /Type /Pages /Count ${pages.length} /Kids [$kids] >>');
      for (final page in pages) {
        final p = Placement(page.w, page.h, a4);
        final id = offsets.length;
        final resource = font == null ? '' : '/Font << /F $firstFont 0 R >>';
        object(
          '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${_n(p.width)} ${_n(p.height)}] '
          '/Resources << /XObject << /I ${id + 1} 0 R >> $resource >> /Contents ${id + 2} 0 R >>',
        );
        final rgb = page.rgb;
        final binary = page.binaryRaster == true;
        if (rgb == null && (binary || page.raster!.endsWith('.png'))) {
          throw StateError('Pratinjau belum diproses untuk ekspor.');
        }
        final samples = binary
            ? '/ColorSpace /DeviceGray /BitsPerComponent 1 /Interpolate false'
            : '/ColorSpace /DeviceRGB /BitsPerComponent 8';
        object(
          '/Type /XObject /Subtype /Image /Width ${page.w} /Height ${page.h} '
          '$samples /Filter /${rgb == null ? 'DCTDecode' : 'FlateDecode'}',
          File(rgb ?? page.raster!).readAsBytesSync(),
        );
        final content = StringBuffer(
          'q ${_n(page.w * p.scale)} 0 0 ${_n(page.h * p.scale)} ${_n(p.dx)} ${_n(p.dy)} cm /I Do Q\n',
        );
        if (font != null) {
          final visible = page.finalParts.toList();
          for (final (index, part) in visible.indexed) {
            final next = index + 1 < visible.length ? visible[index + 1] : null;
            final space =
                next != null &&
                !next.hand &&
                !part.hand &&
                next.line == part.line &&
                next.block == part.block;
            content.writeln(font.overlay(part, p.map(part.box), space));
          }
        }
        object('', ascii.encode(content.toString()));
      }
      if (font != null) {
        final f = firstFont;
        object(
          '<< /Type /Font /Subtype /Type0 /BaseFont /Baca /Encoding /Identity-H '
          '/DescendantFonts [${f + 1} 0 R] /ToUnicode ${f + 2} 0 R >>',
        );
        object(
          '<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Baca '
          '/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> '
          '/FontDescriptor ${f + 3} 0 R /CIDToGIDMap ${f + 4} 0 R /W [0 [${font.widths.join(' ')}]] >>',
        );
        object('', ascii.encode(font.unicode));
        object(
          '<< /Type /FontDescriptor /FontName /Baca /Flags 32 /FontBBox [-1000 -500 2000 1500] '
          '/Ascent ${font.metric(4)} /Descent ${font.metric(6)} /CapHeight 720 /ItalicAngle 0 /StemV 80 /FontFile2 ${f + 5} 0 R >>',
        );
        object('', [
          for (final g in font.glyphs) ...[g >> 8, g & 255],
        ]);
        object('/Length1 ${font.bytes.length}', font.bytes);
      }
      final xref = file.positionSync();
      line('xref\n0 ${offsets.length}\n0000000000 65535 f ');
      for (final offset in offsets.skip(1)) {
        line('${offset.toString().padLeft(10, '0')} 00000 n ');
      }
      line(
        'trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF',
      );
    } finally {
      file.closeSync();
    }
  }
}
