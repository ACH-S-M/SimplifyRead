import '../core/models.dart';

typedef Prepared = ({Book book, WordData? word});
typedef Picked = ({String type, String name, String path, String hash});

abstract interface class Repository {
  Future<void> init();
  Future<List<Book>> list();
  Future<Map<String, String>> preferences();
  Future<void> prefer(String key, String value);
  Future<Picked?> pick();
  Future<bool> external(bool confirmed);
  Future<void> cancel();
  Future<Prepared> import(Picked file);
  Future<WordData> word(String path);
  Future<void> touch(int id);
  Future<void> position(int id, Location location);
  Future<void> favorite(Book book);
  Future<void> delete(Book book);
  Future<List<Mark>> marks(int id);
  Future<void> mark(int id, Location location);
  Future<void> unmark(int id);
}
