import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readlyynes/core/models.dart';
import 'package:readlyynes/library/repository.dart';
import 'package:readlyynes/main.dart';

class FakeLibrary extends Fake implements Repository {
  FakeLibrary({this.fail = false, this.books = const []});
  bool fail;
  List<Book> books;
  @override
  Future<void> init() async {
    if (fail) throw StateError('offline');
  }

  @override
  Future<List<Book>> list() async => books;
  @override
  Future<Map<String, String>> preferences() async => {};
  @override
  Future<void> favorite(Book b) async {
    books = [
      for (final e in books)
        if (e.id == b.id)
          Book(b.id, b.name, b.path, b.size, b.opened, !b.star, b.location)
        else
          e,
    ];
  }

  @override
  Future<void> delete(Book b) async {
    books = books.where((e) => e.id != b.id).toList();
  }
}

const sample = Book(
  1,
  'Memo.docx',
  '/private',
  1000,
  1,
  false,
  WordLocation(1, 10),
);

void main() {
  testWidgets('Pustaka kosong hanya menawarkan satu impor', (tester) async {
    await tester.pumpWidget(Baca(FakeLibrary()));
    await tester.pumpAndSettle();
    expect(find.text('Buka dokumen pertama'), findsOneWidget);
    expect(find.text('Buka file'), findsOneWidget);
    expect(find.text('Lanjutkan membaca'), findsNothing);
    await tester.tap(find.text('Buka file'));
    await tester.pumpAndSettle();
    expect(find.text('Pilih file'), findsOneWidget);
    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    expect(find.text('Buka dokumen pertama'), findsOneWidget);
  });
  testWidgets('Coba lagi setelah gagal membuka pustaka', (tester) async {
    final repo = FakeLibrary(fail: true);
    await tester.pumpWidget(Baca(repo));
    await tester.pumpAndSettle();
    repo.fail = false;
    await tester.tap(find.text('Coba lagi'));
    await tester.pumpAndSettle();
    expect(find.text('Buka dokumen pertama'), findsOneWidget);
  });
  testWidgets('Filter nama, favorit, batalkan dan konfirmasi hapus', (
    tester,
  ) async {
    final repo = FakeLibrary(books: const [sample]);
    await tester.pumpWidget(Baca(repo));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'lain');
    await tester.pumpAndSettle();
    expect(find.text('Memo.docx'), findsNothing);
    await tester.enterText(find.byType(TextField), 'mEmO');
    await tester.pumpAndSettle();
    expect(find.text('Memo.docx'), findsOneWidget);
    Future<void> action(String name) async {
      await tester.tap(find.byTooltip('Opsi Memo.docx'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await action('Tambahkan ke favorit');
    expect(repo.books.single.star, isTrue);
    await tester.tap(find.text('Favorit'));
    await tester.pumpAndSettle();
    expect(find.text('Memo.docx'), findsOneWidget);
    await tester.tap(find.text('Beranda'));
    await tester.pumpAndSettle();
    await action('Hapus salinan');
    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    expect(repo.books, hasLength(1));
    await action('Hapus salinan');
    await tester.tap(find.text('Hapus'));
    await tester.pumpAndSettle();
    expect(repo.books, isEmpty);
  });
}
