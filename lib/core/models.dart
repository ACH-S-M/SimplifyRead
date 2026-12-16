import 'dart:convert';

sealed class Location {
  const Location(this.index, this.total);
  final int index, total;
  double get progress => (index + 1) / total;
  String get label;
  String encode() => jsonEncode({
    'index': index,
    'total': total,
    if (this is WordLocation) 'offset': (this as WordLocation).offset,
  });
  static Location decode(String value) {
    final map = jsonDecode(value) as Map;
    final total = map['total'] as int;
    final index = map['index'] as int;
    if (total <= 0 || index < 0 || index >= total)
      throw const FormatException();
    return map.containsKey('offset')
        ? WordLocation(index, total, (map['offset'] as num).toDouble())
        : PdfLocation(index + 1, total);
  }
}

class PdfLocation extends Location {
  const PdfLocation(int page, int total) : super(page - 1, total);
  int get page => index + 1;
  @override
  String get label => 'Halaman $page dari $total';
  static int? valid(String input, int total) {
    final n = int.tryParse(input.trim());
    return n != null && n >= 1 && n <= total ? n : null;
  }
}

class WordLocation extends Location {
  const WordLocation(super.index, super.total, [this.offset = 0]);
  // Index is stable for a given file hash. Offset is relative to block height.
  final double offset;
  @override
  String get label => '${(progress * 100).round()}% · Blok ${index + 1}';
}

class Book {
  const Book(
    this.id,
    this.name,
    this.path,
    this.size,
    this.opened,
    this.star,
    this.location,
  );
  final int id, size, opened;
  final String name, path;
  final bool star;
  final Location location;
  bool get pdf => location is PdfLocation;
  String get title =>
      name.replaceFirst(RegExp(r'\.(docx|pdf)$', caseSensitive: false), '');
  String get format => pdf ? 'PDF' : 'Word';
  bool matches(String query, String filter) =>
      (filter == 'Semua' || filter == format) &&
      name.toLowerCase().contains(query.trim().toLowerCase());
}

class Mark {
  const Mark(this.id, this.location, this.label);
  final int id;
  final Location location;
  final String label;
}

String bytesLabel(int n) => n < 1024
    ? '$n B'
    : n < 1048576
    ? '${(n / 1024).ceil()} KB'
    : '${(n / 1048576).toStringAsFixed(1).replaceFirst('.', ',')} MB';

class WordData {
  WordData(Map raw)
    : blocks = (raw['blocks'] as List).cast<Map>(),
      partial = raw['partial'] == true;
  final List<Map> blocks;
  final bool partial;
  late final List<String> texts = blocks.map((b) {
    if (b['rows'] != null)
      return (b['rows'] as List)
          .map((row) => (row as List).join('\t'))
          .join('\n');
    return (b['spans'] as List).map((s) => s['text'] ?? '\uFFFC').join();
  }).toList();
  List<Hit> find(String query) {
    if (query.isEmpty) return [];
    final pattern = RegExp(
      RegExp.escape(query),
      caseSensitive: false,
      unicode: true,
    );
    return [
      for (int i = 0; i < texts.length; i++)
        for (final m in pattern.allMatches(texts[i]))
          (block: i, start: m.start, end: m.end),
    ];
  }
}

typedef Hit = ({int block, int start, int end});

class Problem implements Exception {
  const Problem(this.message);
  final String message;
}
