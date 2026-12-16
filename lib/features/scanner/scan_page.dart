enum ScanMode {
  print('Cetak'),
  hand('Tulisan tangan'),
  mixed('Campuran');

  const ScanMode(this.label);
  final String label;
}

enum Quality {
  low('Hemat', 1600, 70),
  standard('Standar', 2400, 85),
  high('Tinggi', 3200, 92);

  const Quality(this.label, this.edge, this.jpeg);
  final String label;
  final int edge, jpeg;
}

enum Recognition { pending, ready, empty, failed }

class Box {
  const Box(this.left, this.top, this.right, this.bottom);
  final double left, top, right, bottom;
  double get width => right - left;
  double get height => bottom - top;
  List<double> get values => [left, top, right, bottom];
  factory Box.from(List values) => Box(
    (values[0] as num).toDouble(),
    (values[1] as num).toDouble(),
    (values[2] as num).toDouble(),
    (values[3] as num).toDouble(),
  );
  bool overlaps(Box b) =>
      left < b.right && right > b.left && top < b.bottom && bottom > b.top;
  Box union(Box b) => Box(
    left < b.left ? left : b.left,
    top < b.top ? top : b.top,
    right > b.right ? right : b.right,
    bottom > b.bottom ? bottom : b.bottom,
  );
}

class Segment {
  Segment(
    this.box,
    this.raw, {
    this.hand = false,
    this.line = 0,
    this.block = 0,
  });
  final Box box;
  final String raw;
  final int line, block;
  final bool hand;
  final Object id = Object();
  String? correction;
  bool skipped = false, confirmed = false;
  String get text => skipped ? '' : (correction ?? raw).trim();
  bool get pending => hand && !confirmed && !skipped;
}

class ScanPage {
  ScanPage(this.source, this.width, this.height, this.corners);
  final String source;
  late String preview;
  String get id => source;
  final int width, height;
  List<double> corners;
  int turns = 0, filter = 0, revision = 0;
  String? raster;
  int w = 0, h = 0;
  ScanMode mode = ScanMode.print;
  final hands = <Box>[], ignored = <Box>[];
  Recognition status = Recognition.pending;
  List<Segment> parts = [];
  String get text {
    final result = StringBuffer();
    Segment? previous;
    for (final part in parts.where((p) => p.text.isNotEmpty)) {
      if (previous != null)
        result.write(
          previous.hand ||
                  part.hand ||
                  part.line != previous.line ||
                  part.block != previous.block
              ? '\n'
              : ' ',
        );
      result.write(part.text);
      previous = part;
    }
    return result.toString();
  }

  void invalidate({bool image = false}) {
    revision++;
    if (image) raster = null;
    parts = [];
    status = Recognition.pending;
  }

  void split(int index, double fraction) {
    final old = parts[index], b = old.box;
    final y = b.top + b.height * fraction;
    parts.replaceRange(index, index + 1, [
      Segment(Box(b.left, b.top, b.right, y), '', hand: true),
      Segment(Box(b.left, y, b.right, b.bottom), '', hand: true),
    ]);
  }

  void merge(int index) {
    final a = parts[index], b = parts[index + 1];
    parts.replaceRange(index, index + 2, [
      Segment(a.box.union(b.box), '', hand: true)
        ..correction = [a.text, b.text].where((t) => t.isNotEmpty).join(' '),
    ]);
  }
}

List<Segment> readingOrder(List<Segment> segments) {
  final sorted = [...segments]..sort((a, b) => a.box.top.compareTo(b.box.top));
  final output = <Segment>[];
  int index = 0;
  while (index < sorted.length) {
    final first = sorted[index++];
    final row = [first];
    final center = first.box.top + first.box.height / 2;
    while (index < sorted.length && sorted[index].box.top < center) {
      row.add(sorted[index++]);
    }
    row.sort((a, b) => a.box.left.compareTo(b.box.left));
    output.addAll(row);
  }
  return output;
}
