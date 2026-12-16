import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/models.dart';
import 'repository.dart';

class Shelf {
  const Shelf({this.books, this.settings = const {}, this.failed = false});
  final List<Book>? books;
  final Map<String, String> settings;
  final bool failed;
  String get theme => settings['theme'] ?? 'Sistem';
  double get size => double.tryParse(settings['size'] ?? '') ?? 18;
  String get paper => settings['paper'] ?? 'Otomatis';
}

class LibraryCubit extends Cubit<Shelf> {
  LibraryCubit(this.repo) : super(const Shelf());
  final Repository repo;
  Future<void> start() async {
    emit(const Shelf());
    try {
      await repo.init();
      emit(Shelf(books: await repo.list(), settings: await repo.preferences()));
    } catch (_) {
      emit(const Shelf(failed: true));
    }
  }

  Future<void> refresh() async {
    final books = await repo.list();
    if (!isClosed) emit(Shelf(books: books, settings: state.settings));
  }

  Future<void> prefer(String key, String value) async {
    final previous = state.settings;
    emit(Shelf(books: state.books, settings: {...state.settings, key: value}));
    try {
      await repo.prefer(key, value);
    } catch (_) {
      if (!isClosed && state.settings[key] == value) {
        emit(Shelf(books: state.books, settings: previous, failed: true));
      }
    }
  }
}
