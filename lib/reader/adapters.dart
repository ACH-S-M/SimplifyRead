import 'dart:io';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../core/models.dart';
import '../library/repository.dart';

abstract class ReaderAdapter extends ChangeNotifier {
  ReaderAdapter(this.book) : currentLocation = book.location;
  final Book book;
  Location currentLocation;
  bool ready = false, closed = false;
  String query = '';
  int get count;
  int get active;
  bool get searching => false;
  String? get notice => null;
  Future<void> open();
  void search(String value);
  void step(int delta);
  void goToLocation(Location target);
  void changed() {
    if (!closed) notifyListeners();
  }

  @override
  void dispose() {
    closed = true;
    super.dispose();
  }
}

class PdfReader extends ReaderAdapter {
  PdfReader(super.book);
  final controller = PdfViewerController();
  late final finder = PdfTextSearcher(controller);
  PdfDocument? document;
  bool? hasText;
  bool checking = false;
  int epoch = 0;
  @override
  int get count => finder.matches.length;
  @override
  int get active => finder.currentIndex ?? 0;
  @override
  bool get searching => finder.isSearching || checking;
  @override
  String? get notice => hasText == false
      ? 'Teks pada PDF ini tidak dapat dicari.'
      : finder.searchError != null
      ? 'Pencarian gagal. Coba lagi.'
      : null;
  @override
  Future<void> open() async {
    finder.addListener(onSearch);
    if (!await File(book.path).exists())
      throw const Problem('Salinan hilang. Buka kembali file asli.');
  }

  void attached(PdfDocument doc, PdfViewerController ctrl) {
    if (closed) return;
    document = doc;
    ready = true;
    changed();
  }

  void page(int? n) {
    if (!ready || closed || n == null) return;
    currentLocation = PdfLocation(n, document!.pages.length);
    changed();
  }

  void onSearch() {
    if (closed || !controller.isReady) return;
    controller.invalidate();
    if (query.isNotEmpty &&
        !finder.isSearching &&
        finder.isSearchComplete &&
        !checking &&
        count == 0 &&
        hasText == null) {
      inspect(epoch);
    }
    changed();
  }

  Future<void> inspect(int token) async {
    checking = true;
    try {
      for (final page in document!.pages) {
        final text = await page.loadStructuredText(ensureLoaded: true);
        if (closed || token != epoch) return;
        if (text.fullText.trim().isNotEmpty) {
          hasText = true;
          return;
        }
      }
      hasText = false;
    } catch (_) {
      if (!closed && epoch == token) hasText = null;
    } finally {
      if (!closed && epoch == token) {
        checking = false;
        changed();
      }
    }
  }

  @override
  void search(String value) {
    query = value.trim();
    epoch++;
    checking = false;
    if (query.isEmpty) {
      finder.resetTextSearch();
    } else {
      finder.startTextSearch(query, searchImmediately: true);
    }
    changed();
  }

  @override
  void step(int delta) {
    if (count > 0) finder.goToMatchOfIndex((active + delta) % count);
  }

  @override
  void goToLocation(Location target) {
    if (ready &&
        target is PdfLocation &&
        target.page >= 1 &&
        target.page <= document!.pages.length) {
      controller.goToPage(pageNumber: target.page);
    }
  }

  @override
  void dispose() {
    finder.removeListener(onSearch);
    finder.dispose();
    document = null;
    super.dispose();
  }
}

class DocxReader extends ReaderAdapter {
  DocxReader(super.book, this.repository, this.preloaded);
  final Repository repository;
  final WordData? preloaded;
  late final WordData data;
  final scroll = ItemScrollController();
  final offset = ScrollOffsetController();
  final positions = ItemPositionsListener.create();
  List<Hit> hits = [];
  final Map<int, List<Hit>> byBlock = {};
  @override
  int get count => hits.length;
  @override
  int active = 0;
  bool restoring = true;
  int generation = 0;
  @override
  Future<void> open() async {
    data = preloaded ?? await repository.word(book.path);
    if (closed) return;
    positions.itemPositions.addListener(track);
    ready = true;
    restore(currentLocation as WordLocation, initial: true);
  }

  void track() {
    if (closed || restoring) return;
    final visible = positions.itemPositions.value.where(
      (p) => p.itemTrailingEdge > 0.001 && p.itemLeadingEdge < 1,
    );
    if (visible.isEmpty) return;
    final first = visible.reduce((a, b) => a.index < b.index ? a : b);
    final extent = first.itemTrailingEdge - first.itemLeadingEdge;
    if (extent <= 0) return;
    final fraction = (-first.itemLeadingEdge / extent)
        .clamp(0.0, 1.0)
        .toDouble();
    final next = WordLocation(first.index, data.blocks.length, fraction);
    if (currentLocation.encode() != next.encode()) {
      currentLocation = next;
      changed();
    }
  }

  double viewport = 0;
  void restore(WordLocation target, {bool initial = false}) {
    restoring = true;
    final token = ++generation;
    currentLocation = target;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (closed || token != generation) return;
      if (!initial && scroll.isAttached) {
        scroll.jumpTo(index: target.index);
      }
      // Let the first list layout publish the measured block height.
      if (!initial || target.offset > 0) {
        WidgetsBinding.instance.scheduleFrame();
        await WidgetsBinding.instance.endOfFrame;
      }
      if (closed || token != generation) return;
      final p = positions.itemPositions.value
          .where((e) => e.index == target.index)
          .firstOrNull;
      if (p != null && target.offset > 0 && viewport > 0) {
        await offset.animateScroll(
          offset:
              target.offset *
              (p.itemTrailingEdge - p.itemLeadingEdge) *
              viewport,
          duration: const Duration(milliseconds: 1),
        );
      }
      if (closed || token != generation) return;
      restoring = false;
      changed();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void goToLocation(Location target) {
    if (target is WordLocation) {
      restore(target);
      changed();
    }
  }

  @override
  void search(String value) {
    query = value.trim();
    hits = data.find(query);
    byBlock.clear();
    for (final hit in hits) {
      (byBlock[hit.block] ??= []).add(hit);
    }
    active = 0;
    if (hits.isNotEmpty) {
      step(0);
    } else {
      changed();
    }
  }

  @override
  void step(int delta) {
    if (count == 0) return;
    active = (active + delta) % count;
    goToLocation(WordLocation(hits[active].block, data.blocks.length));
  }

  @override
  void dispose() {
    positions.itemPositions.removeListener(track);
    generation++;
    super.dispose();
  }
}
