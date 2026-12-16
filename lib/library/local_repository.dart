import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite/sqflite.dart';

import '../core/models.dart';
import 'copies.dart';
import 'repository.dart';

String explain(Object e) {
  if (e is Problem) return e.message;
  if (e is PlatformException) {
    return switch (e.code) {
      'format' =>
        'Isi dan format file tidak sesuai. Pilih PDF, DOCX, atau DOC.',
      'large' => 'Ukuran dokumen melebihi batas.',
      'locked' => 'Dokumen terkunci. Pilih salinan tanpa kata sandi.',
      'space' => 'Ruang penyimpanan tidak cukup.',
      'picker' => 'Pemilih file tidak tersedia.',
      _ => 'Dokumen tidak dapat dibuka. File rusak atau tidak didukung.',
    };
  }
  if (e is FileSystemException && e.osError?.errorCode == 28 ||
      e is DatabaseException && e.toString().contains('SQLITE_FULL'))
    return 'Ruang penyimpanan tidak cukup.';
  return 'Dokumen tidak dapat dibuka. Periksa file atau ruang penyimpanan.';
}

class LocalRepository implements Repository {
  static const channel = MethodChannel('baca/storage');
  late String root;
  late Database db;
  int generation = 0;
  int get now => DateTime.now().millisecondsSinceEpoch;

  @override
  Future<void> init() async {
    root = (await channel.invokeMethod<String>('root'))!;
    db = await openDatabase(
      '$root/baca.db',
      version: 1,
      onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
      onCreate: _create,
      onUpgrade: (d, old, v) async {
        if (old < 1) await _create(d, v);
      },
    );
    final rows = await db.query('documents', columns: ['relativePath']);
    await Copies(root)
        .recover(rows.map((r) => r['relativePath'] as String).toSet());
  }

  Future<void> _create(Database d, int v) async {
    await d.execute(
      'CREATE TABLE documents(id INTEGER PRIMARY KEY AUTOINCREMENT, sha256 TEXT NOT NULL UNIQUE,displayName TEXT NOT NULL,relativePath TEXT NOT NULL,type TEXT NOT NULL,sizeBytes INTEGER NOT NULL,lastOpenedAt INTEGER NOT NULL,favorite INTEGER NOT NULL DEFAULT 0,locationJson TEXT NOT NULL)',
    );
    await d.execute(
      'CREATE TABLE bookmarks(id INTEGER PRIMARY KEY,documentId INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,locationJson TEXT NOT NULL,label TEXT NOT NULL,createdAt INTEGER NOT NULL)',
    );
    await d.execute(
      'CREATE TABLE settings(name TEXT PRIMARY KEY,value TEXT NOT NULL)',
    );
  }

  Book _book(Map r) => Book(
    r['id'],
    r['displayName'],
    '$root/${r['relativePath']}',
    r['sizeBytes'],
    r['lastOpenedAt'],
    r['favorite'] == 1,
    Location.decode(r['locationJson']),
  );
  @override
  Future<List<Book>> list() async => (await db.query(
    'documents',
    orderBy: 'lastOpenedAt DESC,id DESC',
  )).map(_book).toList();
  @override
  Future<Map<String, String>> preferences() async => {
    for (final r in await db.query('settings'))
      r['name'] as String: r['value'] as String,
  };
  @override
  Future<void> prefer(String key, String value) async {
    await db.insert('settings', {
      'name': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<Picked?> pick() async {
    final r = await channel.invokeMapMethod<String, dynamic>('pick');
    if (r == null) return null;
    return (
      name: r['name'] as String,
      type: r['type'] as String,
      path: (r['path'] ?? '') as String,
      hash: (r['hash'] ?? '') as String,
    );
  }

  @override
  Future<bool> external(bool confirmed) async =>
      await channel.invokeMethod<bool>('external', confirmed) ?? false;
  @override
  Future<void> cancel() {
    generation++;
    return channel.invokeMethod<void>('cancel');
  }

  @override
  Future<WordData> word(String path) async {
    if (!await File(path).exists())
      throw const Problem('Salinan hilang. Buka kembali file asli.');
    final messenger = RootIsolateToken.instance!;
    return Isolate.run(() async {
      BackgroundIsolateBinaryMessenger.ensureInitialized(messenger);
      final data = WordData(
        (await LocalRepository.channel.invokeMapMethod('docx', path))!,
      );
      data.texts;
      return data;
    });
  }

  @override
  Future<Prepared> import(Picked file) async {
    final version = generation;
    final temp = File(file.path);
    final name = '${file.hash}.${file.type}';
    try {
      final old = await db.query(
        'documents',
        where: 'sha256=?',
        whereArgs: [file.hash],
      );
      return await Copies(root).commit<Prepared>(
        temp: temp,
        name: name,
        existing: old.isEmpty ? null : (book: _book(old.first), word: null),
        validate: (f) async {
          WordData? parsed;
          final Location location;
          if (file.type == 'pdf') {
            try {
              final pdf = await PdfDocument.openFile(f.path);
              try {
                if (pdf.isEncrypted)
                  throw const Problem(
                    'PDF terkunci. Pilih salinan tanpa kata sandi.',
                  );
                if (pdf.pages.isEmpty)
                  throw const Problem('PDF tidak memiliki halaman.');
                location = PdfLocation(1, pdf.pages.length);
              } finally {
                await pdf.dispose();
              }
            } on Problem {
              rethrow;
            } catch (e) {
              if (e.toString().toLowerCase().contains('password'))
                throw const Problem(
                  'PDF terkunci. Pilih salinan tanpa kata sandi.',
                );
              throw const Problem('PDF rusak atau terkunci.');
            }
          } else {
            parsed = await word(f.path);
            location = WordLocation(0, parsed.blocks.length);
          }
          if (version != generation) throw const Problem('Impor dibatalkan.');
          return (
            book: Book(0, file.name, '$root/$name', 0, now, false, location),
            word: parsed,
          );
        },
        save: (value, size) async {
          if (version != generation) throw const Problem('Impor dibatalkan.');
          final b = value.book;
          final id = await db.insert('documents', {
            'sha256': file.hash,
            'displayName': file.name,
            'relativePath': name,
            'type': file.type,
            'sizeBytes': size,
            'lastOpenedAt': b.opened,
            'locationJson': b.location.encode(),
          });
          return (
            book: Book(id, b.name, b.path, size, b.opened, false, b.location),
            word: value.word,
          );
        },
      );
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> _update(int id, Map<String, Object> values) async {
    await db.update('documents', values, where: 'id=?', whereArgs: [id]);
  }

  @override
  Future<void> touch(int id) => _update(id, {'lastOpenedAt': now});
  @override
  Future<void> position(int id, Location location) =>
      _update(id, {'locationJson': location.encode()});
  @override
  Future<void> favorite(Book book) =>
      _update(book.id, {'favorite': book.star ? 0 : 1});
  @override
  Future<void> delete(Book book) async {
    final f = File(book.path);
    final trash = await f.exists()
        ? await f.rename('${book.path}.trash')
        : null;
    try {
      await db.delete('documents', where: 'id=?', whereArgs: [book.id]);
    } catch (_) {
      await trash?.rename(book.path);
      rethrow;
    }
    await trash?.delete();
  }

  @override
  Future<List<Mark>> marks(int id) async =>
      (await db.query(
            'bookmarks',
            where: 'documentId=?',
            whereArgs: [id],
            orderBy: 'createdAt',
          ))
          .map(
            (r) => Mark(
              r['id'] as int,
              Location.decode(r['locationJson'] as String),
              r['label'] as String,
            ),
          )
          .toList();
  @override
  Future<void> mark(int id, Location location) async {
    await db.insert('bookmarks', {
      'documentId': id,
      'locationJson': location.encode(),
      'label': location.label,
      'createdAt': now,
    });
  }

  @override
  Future<void> unmark(int id) async {
    await db.delete('bookmarks', where: 'id=?', whereArgs: [id]);
  }
}
