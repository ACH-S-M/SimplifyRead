enum ScanMode {
  print('Cetak'),
  hand('Tulisan tangan'),
  mixed('Campuran');

  const ScanMode(this.label);
  final String label;
}

/// Kontrol pengurangan bayangan per halaman (PRD v2.2 §3.3).
enum ShadowMode {
  off('Mati', 0),
  auto('Otomatis', 1),
  light('Ringan', 2),
  strong('Kuat', 3);

  const ShadowMode(this.label, this.code);
  final String label;
  final int code;

  static ShadowMode fromCode(int? code) =>
      ShadowMode.values.firstWhere((m) => m.code == code, orElse: () => off);
}

/// Gerbang rilis PRD v2.2 §6: pertahankan Mati sebagai default sampai target
/// evaluasi pada set uji akhir terpenuhi, lalu ubah ke ShadowMode.auto.
const ShadowMode defaultShadowMode = ShadowMode.off;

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
  Box scaled(double sx, double sy) =>
      Box(left * sx, top * sy, right * sx, bottom * sy);
  bool overlaps(Box b) =>
      left < b.right && right > b.left && top < b.bottom && bottom > b.top;
  Box union(Box b) => Box(
    left < b.left ? left : b.left,
    top < b.top ? top : b.top,
    right > b.right ? right : b.right,
    bottom > b.bottom ? bottom : b.bottom,
  );
}

class RiskRegion {
  const RiskRegion(this.box, this.reason);
  final Box box;
  final String reason;

  String get label => switch (reason) {
    'dark' => 'Area terlalu gelap atau tertutup',
    'glare' => 'Pantulan cahaya berlebih',
    'stroke_loss' => 'Goresan tipis berisiko pudar',
    _ => 'Tulisan di bagian ini kurang jelas',
  };

  Map<String, dynamic> toMap() => {'box': box.values, 'reason': reason};

  factory RiskRegion.fromMap(Map raw) => RiskRegion(
    Box.from(raw['box'] as List),
    (raw['reason'] as String?) ?? 'risk',
  );
}

/// Lapisan inspeksi lokal hanya untuk build debug (dinonaktifkan di rilis, PRD §7.3).
class DebugLayers {
  DebugLayers({this.polygon, this.background, this.shadowMap, this.ocrInput});
  String? polygon;
  String? background;
  String? shadowMap;
  String? ocrInput;

  bool get hasAny =>
      (polygon?.isNotEmpty ?? false) ||
      (background?.isNotEmpty ?? false) ||
      (shadowMap?.isNotEmpty ?? false) ||
      (ocrInput?.isNotEmpty ?? false);
}

class Segment {
  Segment(
    this.box,
    this.raw, {
    this.hand = false,
    this.line = 0,
    this.block = 0,
    this.needsReview = false,
    this.note,
    this.alternative,
  });
  final Box box;
  final String raw;
  final int line, block;
  final bool hand;
  final bool needsReview;
  final String? note, alternative;
  final Object id = Object();
  String? correction;
  bool skipped = false, confirmed = false;
  String get text => skipped ? '' : (correction ?? raw).trim();
  Segment at(Box position) =>
      Segment(
          position,
          raw,
          hand: hand,
          line: line,
          block: block,
          needsReview: needsReview,
          note: note,
          alternative: alternative,
        )
        ..skipped = skipped
        ..correction = correction
        ..confirmed = confirmed;

  bool get reviewRequired => hand || needsReview;
  bool get pending => reviewRequired && !confirmed && !skipped;
}

class ScanPage {
  ScanPage(this.source, this.width, this.height, this.corners);
  final String source;
  late String preview;
  String get id => source;
  final int width, height;
  List<double> corners;
  bool cornersAmbiguous = false;
  String? boundaryHint;
  int turns = 0, revision = 0;
  bool? binaryRaster;
  ShadowMode shadowMode = defaultShadowMode;
  ShadowMode appliedShadowMode = defaultShadowMode;
  bool fallbackApplied = false;
  String? workingSource;
  String? raster, rgb;
  // Coordinates in the upright, perspective-corrected page, in [0, 1].
  final locked = <Box>[];
  List<List<double>> get lockValues => locked.map((b) => b.values).toList();
  int w = 0, h = 0;
  int renderedEdge = 0;
  ScanMode mode = ScanMode.print;
  final hands = <Box>[], ignored = <Box>[];
  List<RiskRegion> riskRegions = [];
  DebugLayers? debugLayers;
  Recognition status = Recognition.pending;
  List<Segment> parts = [];

  // Normalized snapshots stay separate from exportable text until recognition succeeds.
  List<Segment> _retained = [];
  final _changed = <Box>[];

  bool inheritReview(ScanPage original) {
    if (original.w <= 0 ||
        original.h <= 0 ||
        w <= 0 ||
        h <= 0 ||
        source != original.source ||
        turns != original.turns ||
        mode != original.mode ||
        corners.length != original.corners.length) {
      return false;
    }
    for (var i = 0; i < corners.length; i++) {
      if (corners[i] != original.corners[i]) return false;
    }
    bool sameAreas(List<Box> a, List<Box> b) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        final x = a[i].scaled(1 / w, 1 / h).values;
        final y = b[i].scaled(1 / original.w, 1 / original.h).values;
        for (var j = 0; j < 4; j++) {
          if ((x[j] - y[j]).abs() > 1e-6) return false;
        }
      }
      return true;
    }

    if (!sameAreas(hands, original.hands) ||
        !sameAreas(ignored, original.ignored)) {
      return false;
    }
    final sameFilter = shadowMode == original.shadowMode;
    final previous = original._retained.isNotEmpty
        ? original._retained
        : [
            for (final p in original.parts)
              p.at(p.box.scaled(1 / original.w, 1 / original.h)),
          ];
    if (previous.isEmpty) return true;
    if (sameFilter &&
        (original.status == Recognition.ready ||
            original._changed.isNotEmpty)) {
      _changed.addAll(original._changed);
      _changed.addAll(locked.where((b) => !original.locked.contains(b)));
      _changed.addAll(original.locked.where((b) => !locked.contains(b)));
    }
    _retained = previous
        .where(
          (p) =>
              _changed.isNotEmpty ||
              p.confirmed ||
              p.skipped ||
              p.correction != null,
        )
        .toList();
    return true;
  }

  // Expand each change to surrounding text lines, then merge overlapping bands.
  List<Box> get recognitionBands {
    final result = <Box>[];
    for (final b in _changed) {
      var band = Box(
        0,
        (b.top - .015).clamp(0.0, 1.0),
        1,
        (b.bottom + .015).clamp(0.0, 1.0),
      );
      for (final p in _retained) {
        if (p.box.overlaps(band)) {
          band = band.union(
            Box(
              0,
              (p.box.top - .003).clamp(0.0, 1.0),
              1,
              (p.box.bottom + .003).clamp(0.0, 1.0),
            ),
          );
        }
      }
      result.removeWhere((other) {
        if (!other.overlaps(band)) return false;
        band = band.union(other);
        return true;
      });
      result.add(band);
    }
    return result.map((b) => b.scaled(w.toDouble(), h.toDouble())).toList();
  }

  List<Segment> mergeRecognized(List<Segment> fresh) {
    if (_retained.isEmpty) return fresh;
    final bands = recognitionBands;
    final kept = <Segment>[];
    for (final p in _retained) {
      final box = p.box.scaled(w.toDouble(), h.toDouble());
      if (p.confirmed ||
          p.skipped ||
          p.correction != null ||
          (bands.isNotEmpty && !bands.any(box.overlaps))) {
        kept.add(p.at(box));
      }
    }
    _retained = [];
    _changed.clear();
    return readingOrder([
      ...kept,
      ...fresh.where((p) => !kept.any((old) => old.box.overlaps(p.box))),
    ]);
  }

  bool get hasRisk => riskRegions.isNotEmpty;

  Iterable<Segment> get finalParts =>
      parts.where((p) => !p.pending && p.text.isNotEmpty);
  String get finalText => _join(finalParts);
  String get text => _join(parts.where((p) => p.text.isNotEmpty));

  String _join(Iterable<Segment> segments) {
    final result = StringBuffer();
    Segment? previous;
    for (final part in segments) {
      if (previous != null) {
        result.write(
          previous.hand ||
                  part.hand ||
                  part.line != previous.line ||
                  part.block != previous.block
              ? '\n'
              : ' ',
        );
      }
      result.write(part.text);
      previous = part;
    }
    return result.toString();
  }

  void invalidate({bool image = false, bool keepWorking = false}) {
    revision++;
    if (image) {
      raster = rgb = null;
      binaryRaster = null;
      renderedEdge = 0;
      fallbackApplied = false;
      riskRegions = [];
      if (!keepWorking) workingSource = null;
    }
    parts = [];
    _retained = [];
    _changed.clear();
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
