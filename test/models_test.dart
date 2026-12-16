import 'package:flutter_test/flutter_test.dart';
import 'package:readlyynes/core/models.dart';

void main() {
  test('PDF menggunakan nomor halaman mulai satu', () {
    expect(PdfLocation.valid('0', 30), isNull);
    expect(PdfLocation.valid('31', 30), isNull);
    expect(
      (Location.decode(const PdfLocation(17, 30).encode()) as PdfLocation).page,
      17,
    );
  });
  test('Blok dan offset DOCX bertahan saat diserialisasi', () {
    final back = Location.decode(
      const WordLocation(3, 10, .42).encode(),
    ) as WordLocation;
    expect(back.index, 3);
    expect(back.offset, .42);
  });
  test('Pencarian literal lintas run', () {
    final word = WordData({
      'blocks': [
        {
          'spans': [
            {'text': 'Ke', 'bold': true},
            {'text': 'las kelas'},
          ],
        },
      ],
    });
    expect(word.find('KELAS'), [
      (block: 0, start: 0, end: 5),
      (block: 0, start: 6, end: 11),
    ]);
    expect(word.find('.*'), isEmpty);
  });
}
