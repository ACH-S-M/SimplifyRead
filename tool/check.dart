import 'dart:io';

import '../lib/core/models.dart';
import '../lib/library/copies.dart';

Future<void> main() async {
  const pdf = PdfLocation(17, 30);
  assert((Location.decode(pdf.encode()) as PdfLocation).page == 17);
  for (final s in ['0', '31', '-1', '1.2', 'abc']) {
    assert(PdfLocation.valid(s, 30) == null);
  }
  assert(PdfLocation.valid(' 17 ', 30) == 17);
  const word = WordLocation(54, 100, .23);
  final back = Location.decode(word.encode()) as WordLocation;
  assert(back.index == 54 && back.offset == .23);
  const book = Book(1, 'Draf.docx', '', 1, 2, true, word);
  assert(book.matches('dRaF', 'Word') && !book.matches('', 'PDF'));
  final data = WordData({
    'blocks': [
      {
        'spans': [
          {'text': 'Pene', 'bold': true},
          {'text': 'litian penelitian.'},
        ],
      },
      {
        'rows': [
          ['judul', 'Penelitian'],
        ],
      },
    ],
  });
  final hits = data.find('PENELITIAN');
  assert(
    hits.length == 3 &&
        hits.first == (block: 0, start: 0, end: 10) &&
        hits.last.block == 1,
  );
  assert(data.find('.').length == 1 && data.find('').isEmpty);
  final dir = await Directory('build').createTemp('uji-');
  final copies = Copies(dir.path);
  final temp = File(copies.path('import-x.part'));
  final a = '${'a' * 64}.pdf', b = '${'b' * 64}.pdf';
  final source = File(copies.path('asli.pdf'));
  await source.writeAsString('asli');
  int calls = 0;
  Future<int> add(String name, {int? existing, bool fail = false}) async {
    await source.copy(temp.path);
    return copies.commit<int>(
      temp: temp,
      name: name,
      existing: existing,
      validate: (file) async => ++calls,
      save: (v, size) async {
        if (fail) throw StateError('db');
        return v;
      },
    );
  }

  try {
    final first = await add(a);
    final again = await add(a, existing: first);
    assert(first == again && calls == 1 && !await temp.exists());
    try {
      await add(b, fail: true);
      throw AssertionError();
    } on StateError {
      assert(!await File(copies.path(b)).exists());
    }
    await File(copies.path(a)).rename(copies.path('$a.trash'));
    await temp.writeAsString('sisa');
    await File(copies.path(b)).writeAsString('tanpa entri');
    await copies.recover({a});
    assert(
      await File(copies.path(a)).exists() &&
          !await temp.exists() &&
          !await File(copies.path(b)).exists(),
    );
    assert(await source.readAsString() == 'asli');
  } finally {
    await dir.delete(recursive: true);
  }
  stdout.writeln(
    'OK: lokasi PDF dan DOCX, validasi, filter, pencarian lintas run, deduplikasi, rollback, pemulihan dan file asli.',
  );
}
