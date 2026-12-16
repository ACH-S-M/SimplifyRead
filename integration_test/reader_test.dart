import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:readlyynes/core/models.dart';
import 'package:readlyynes/library/local_repository.dart';
import 'package:readlyynes/library/repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Berkas asli, pembaca, deduplikasi, mulai ulang SQLite dan hapus salinan',
    (tester) async {
      await tester.runAsync(() async {
        await pdfrxFlutterInitialize();
        final repo = LocalRepository();
        await repo.init();
        final original = await repo.list();
        if (original.isNotEmpty)
          throw StateError('Gunakan emulator uji dengan pustaka kosong.');
        Future<Prepared> add(String encoded, String name) async {
          final bytes = base64Decode(encoded);
          expect(
            bytes,
            isNotEmpty,
            reason: 'Gunakan tool/build.ps1 -Integration',
          );
          final temp = File('${repo.root}/import-test.part');
          await temp.writeAsBytes(bytes);
          return repo.import((
            name: name,
            type: name.split('.').last,
            path: temp.path,
            hash: sha256.convert(bytes).toString(),
          ));
        }

        const pdf = String.fromEnvironment('PDF');
        const scan = String.fromEnvironment('SCAN');
        const docx = String.fromEnvironment('WORD');
        final a = (await add(pdf, 'Uji.pdf')).book;
        expect(a.location.total, 30);
        final doc = await PdfDocument.openFile(a.path);
        expect(
          (await doc.pages[16].loadStructuredText(ensureLoaded: true)).fullText,
          contains('halaman 17'),
        );
        await doc.dispose();
        expect((await add(pdf, 'Nama baru.pdf')).book.id, a.id);
        final b = (await add(scan, 'Uji.pdf')).book;
        expect(b.id, isNot(a.id));
        final noText = await PdfDocument.openFile(b.path);
        expect(
          (await noText.pages.first.loadStructuredText(ensureLoaded: true))
              .fullText
              .trim(),
          isEmpty,
        );
        await noText.dispose();
        final w = await add(docx, 'Uji.docx');
        expect(w.word!.blocks, hasLength(505));
        expect(w.word!.find('penelitian'), hasLength(2));
        await repo.position(a.id, const PdfLocation(17, 30));
        await repo.favorite(a);
        await repo.mark(a.id, const PdfLocation(2, 30));
        await repo.mark(a.id, const PdfLocation(17, 30));
        await repo.db.close();
        await repo.init();
        final restored = (await repo.list()).firstWhere((e) => e.id == a.id);
        expect(restored.star, isTrue);
        expect(restored.location.index, 16);
        expect(await repo.marks(a.id), hasLength(2));
        for (final item in await repo.list()) {
          await repo.delete(item);
          expect(await File(item.path).exists(), isFalse);
        }
        expect(await repo.marks(a.id), isEmpty);
        await repo.db.close();
      });
    },
  );
}
