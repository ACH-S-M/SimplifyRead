import 'dart:async';

import 'package:flutter/scheduler.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/models.dart';
import '../library/library_cubit.dart';
import '../library/repository.dart';
import '../library/local_repository.dart';
import '../settings/settings.dart';
import 'adapters.dart';
import 'word_view.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage(this.book, this.repo, this.word, {super.key});
  final Book book;
  final Repository repo;
  final WordData? word;
  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with WidgetsBindingObserver {
  late final ReaderAdapter reader;
  final input = TextEditingController();
  List<Mark> marks = [];
  String? failure;
  bool loaded = false, shown = true, finding = false, leaving = false;
  Timer? saveTimer, typing;
  String? last;
  double? font;
  Future<void> pending = Future.value();
  Book get book => widget.book;
  Repository get repo => widget.repo;
  Mark? get here => marks
      .where((m) => m.location.index == reader.currentLocation.index)
      .firstOrNull;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reader = book.pdf ? PdfReader(book) : DocxReader(book, repo, widget.word);
    reader.addListener(changed);
    last = book.location.encode();
    load();
  }

  Future<void> load() async {
    try {
      marks = await repo.marks(book.id);
      if (!mounted) return;
      await reader.open();
      if (!mounted) return;
      setState(() => loaded = true);
      if (reader case DocxReader r) {
        if (r.data.partial)
          message('Sebagian elemen Word tidak dapat ditampilkan.');
      }
      await repo.touch(book.id);
    } catch (e) {
      if (mounted) setState(() => failure = explain(e));
    }
  }

  void message(String text) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void changed() {
    if (!mounted || leaving) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !leaving) setState(() {});
      });
    } else {
      setState(() {});
    }
    if (!reader.ready || last == reader.currentLocation.encode()) return;
    saveTimer?.cancel();
    saveTimer = Timer(const Duration(milliseconds: 500), flush);
  }

  Future<void> flush() {
    saveTimer?.cancel();
    if (!reader.ready || last == reader.currentLocation.encode())
      return pending;
    final position = reader.currentLocation;
    last = position.encode();
    final storage = repo;
    final id = book.id;
    pending = pending.then((_) => storage.position(id, position)).catchError((
      Object e,
    ) {
      last = null;
      message('Posisi belum tersimpan. Periksa ruang penyimpanan.');
    });
    return pending;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) flush();
  }

  void controls(bool value) {
    setState(() => shown = value);
    SystemChrome.setEnabledSystemUIMode(
      value ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
    );
  }

  Future<void> leave([bool again = false]) async {
    if (leaving) return;
    if (finding && !again) {
      toggle();
      return;
    }
    leaving = true;
    if (!loaded) await repo.cancel();
    await flush();
    if (mounted) Navigator.of(context).pop(again);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    typing?.cancel();
    saveTimer?.cancel();
    reader.removeListener(changed);
    reader.dispose();
    input.dispose();
    if (!shown) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void toggle() {
    typing?.cancel();
    if (finding) {
      input.clear();
      reader.search('');
    }
    setState(() => finding = !finding);
  }

  Future<void> bookmark([Mark? remove]) async {
    try {
      if (remove != null) {
        await repo.unmark(remove.id);
      } else {
        await repo.mark(book.id, reader.currentLocation);
      }
      if (!mounted) return;
      final updated = await repo.marks(book.id);
      if (mounted) setState(() => marks = updated);
    } catch (_) {
      message('Penanda tidak dapat disimpan.');
    }
  }

  Future<void> showMarks() async {
    final selected = await showModalBottomSheet<Mark>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Penanda',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            if (marks.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Belum ada penanda.'),
              ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: marks.length,
                itemBuilder: (_, i) {
                  final m = marks[i];
                  return ListTile(
                    leading: const Icon(Icons.bookmark),
                    title: Text(m.label),
                    onTap: () => Navigator.pop(ctx, m),
                    trailing: IconButton(
                      tooltip: 'Hapus penanda',
                      onPressed: () {
                        Navigator.pop(ctx);
                        bookmark(m);
                      },
                      icon: const Icon(Icons.delete_outline),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted && selected != null) reader.goToLocation(selected.location);
  }

  Future<void> jump(PdfLocation pos) async {
    String? error;
    String value = '';
    final n = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          void submit() {
            final number = PdfLocation.valid(value, pos.total);
            if (number == null) {
              update(() => error = 'Masukkan 1 sampai ${pos.total}');
            } else {
              Navigator.pop(ctx, number);
            }
          }

          return AlertDialog(
            title: const Text('Lompat ke halaman'),
            content: TextField(
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                hintText: '1 – ${pos.total}',
                errorText: error,
              ),
              onChanged: (v) => value = v,
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Batal'),
              ),
              FilledButton(onPressed: submit, child: const Text('Buka')),
            ],
          );
        },
      ),
    );
    if (mounted && n != null) reader.goToLocation(PdfLocation(n, pos.total));
  }

  PreferredSizeWidget top() {
    final ready = reader.ready;
    return AppBar(
      titleSpacing: 0,
      leading: BackButton(onPressed: () => leave()),
      title: finding
          ? TextField(
              controller: input,
              autofocus: true,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                hintText: 'Cari teks',
                border: InputBorder.none,
              ),
              onChanged: (v) {
                typing?.cancel();
                typing = Timer(
                  const Duration(milliseconds: 250),
                  () => reader.search(v),
                );
              },
              onSubmitted: (v) {
                typing?.cancel();
                reader.search(v);
              },
            )
          : Tooltip(
              message: book.name,
              child: Text(
                book.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
      actions: finding
          ? [
              IconButton(
                tooltip: 'Tutup pencarian',
                onPressed: toggle,
                icon: const Icon(Icons.close),
              ),
            ]
          : [
              if (ready) ...[
                IconButton(
                  tooltip: 'Cari teks',
                  onPressed: toggle,
                  icon: const Icon(Icons.search),
                ),
                IconButton(
                  tooltip: here == null
                      ? (book.pdf ? 'Tandai halaman' : 'Tandai blok')
                      : 'Hapus penanda',
                  onPressed: () => bookmark(here),
                  icon: Icon(
                    here == null ? Icons.bookmark_outline : Icons.bookmark,
                    color: here == null
                        ? null
                        : Theme.of(context).colorScheme.secondary,
                  ),
                ),
                IconButton(
                  tooltip: 'Daftar penanda',
                  onPressed: showMarks,
                  icon: const Icon(Icons.bookmarks_outlined),
                ),
              ],
            ],
    );
  }

  Widget results() {
    final n = reader.count;
    final text = reader.query.isEmpty
        ? 'Masukkan kata pencarian'
        : reader.searching
        ? 'Mencari…'
        : reader.notice ??
              (n == 0 ? 'Tidak ada hasil' : '${reader.active + 1} dari $n');
    return Material(
      child: Row(
        children: [
          const SizedBox(width: 16),
          Expanded(child: Semantics(liveRegion: true, child: Text(text))),
          if (n > 0) ...[
            IconButton(
              tooltip: 'Hasil sebelumnya',
              onPressed: () => reader.step(-1),
              icon: const Icon(Icons.keyboard_arrow_up),
            ),
            IconButton(
              tooltip: 'Hasil berikutnya',
              onPressed: () => reader.step(1),
              icon: const Icon(Icons.keyboard_arrow_down),
            ),
          ],
          IconButton(
            tooltip: 'Hapus kata kunci',
            onPressed: () {
              typing?.cancel();
              input.clear();
              reader.search('');
            },
            icon: const Icon(Icons.backspace_outlined),
          ),
        ],
      ),
    );
  }

  Widget toolbar() {
    final loc = reader.currentLocation;
    if (loc is WordLocation)
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          Text('${(loc.progress * 100).round()}%'),
          TextButton.icon(
            onPressed: () => appearance(context),
            icon: const Icon(Icons.text_fields),
            label: const Text('Tampilan'),
          ),
        ],
      );
    final p = loc as PdfLocation;
    final ctrl = (reader as PdfReader).controller;
    final wide =
        MediaQuery.sizeOf(context).width >= 370 &&
        MediaQuery.textScalerOf(context).scale(14) < 19;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        IconButton(
          tooltip: 'Halaman sebelumnya',
          onPressed: p.page == 1
              ? null
              : () => reader.goToLocation(PdfLocation(p.page - 1, p.total)),
          icon: const Icon(Icons.chevron_left),
        ),
        Flexible(
          child: TextButton(
            onPressed: () => jump(p),
            child: Text(
              '${p.page} / ${p.total}',
              semanticsLabel: '${p.label}. Lompat ke halaman',
            ),
          ),
        ),
        IconButton(
          tooltip: 'Halaman berikutnya',
          onPressed: p.page == p.total
              ? null
              : () => reader.goToLocation(PdfLocation(p.page + 1, p.total)),
          icon: const Icon(Icons.chevron_right),
        ),
        if (wide) ...[
          const SizedBox(height: 24, child: VerticalDivider()),
          IconButton(
            tooltip: 'Perkecil',
            onPressed: () => ctrl.zoomDown(),
            icon: const Icon(Icons.zoom_out),
          ),
          IconButton(
            tooltip: 'Perbesar',
            onPressed: () => ctrl.zoomUp(),
            icon: const Icon(Icons.zoom_in),
          ),
        ] else
          PopupMenuButton<bool>(
            tooltip: 'Zoom',
            icon: const Icon(Icons.zoom_in),
            onSelected: (inward) {
              if (inward) {
                ctrl.zoomUp();
              } else {
                ctrl.zoomDown();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: true, child: Text('Perbesar')),
              PopupMenuItem(value: false, child: Text('Perkecil')),
            ],
          ),
      ],
    );
  }

  Widget document(Shelf s) {
    if (failure != null) return error(failure!);
    if (!loaded) return const Center(child: CircularProgressIndicator());
    if (reader case PdfReader pdf) {
      return PdfViewer.file(
        book.path,
        controller: pdf.controller,
        initialPageNumber: (book.location as PdfLocation).page,
        params: PdfViewerParams(
          backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
          onViewerReady: pdf.attached,
          onPageChanged: pdf.page,
          pagePaintCallbacks: [pdf.finder.pageTextMatchPaintCallback],
          errorBannerBuilder: (_, _, _, _) => error('PDF rusak atau terkunci.'),
        ),
      );
    }
    final doc = reader as DocxReader;
    if (font != null && font != s.size)
      doc.restore(doc.currentLocation as WordLocation);
    font = s.size;
    final style = papers[paperName(context, s)]!;
    return ColoredBox(color: style.$1, child: WordView(doc, s.size, style.$2));
  }

  Widget error(String message) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => leave(true),
            child: const Text('Pilih file lain'),
          ),
        ],
      ),
    ),
  );
  Offset? down;
  int downAt = 0;
  @override
  Widget build(BuildContext context) => BlocBuilder<LibraryCubit, Shelf>(
    builder: (context, s) {
      final visible = shown || finding || failure != null;
      return PopScope<bool>(
        canPop: false,
        onPopInvokedWithResult: (did, _) {
          if (!did) leave();
        },
        child: Scaffold(
          appBar: visible ? top() : null,
          body: SafeArea(
            top: false,
            bottom: visible,
            child: Column(
              children: [
                if (finding) results(),
                Expanded(
                  key: const ValueKey('document'),
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (e) {
                      down = e.position;
                      downAt = e.timeStamp.inMilliseconds;
                    },
                    onPointerUp: (e) {
                      if (down != null &&
                          (down! - e.position).distance < 6 &&
                          e.timeStamp.inMilliseconds - downAt < 250 &&
                          !finding &&
                          reader.ready)
                        controls(!visible);
                      down = null;
                    },
                    child: document(s),
                  ),
                ),
                if (visible && reader.ready && failure == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Material(
                      color: Theme.of(context).colorScheme.surface,
                      elevation: 5,
                      shadowColor: const Color(0x400f172a),
                      shape: const StadiumBorder(),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: 56,
                          maxWidth: 500,
                        ),
                        child: toolbar(),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
