import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/models.dart';
import '../core/theme/app_typography.dart';
import '../reader/reader_page.dart';
import '../features/scanner/scanner_cubit.dart';
import '../features/scanner/scanner_screen.dart';
import '../settings/settings.dart';
import 'cards.dart';
import 'library_cubit.dart';
import 'local_repository.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  LibraryCubit get cubit => context.read<LibraryCubit>();
  final search = TextEditingController();
  int tab = 0;
  String filter = 'Semua', fav = 'Semua';
  bool bySize = false;
  String? busy;
  int serial = 0;
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<bool> confirm(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> failed(Object error) async {
    if (!mounted) return;
    final retry = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tidak dapat melanjutkan'),
        content: Text(explain(error)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Tutup'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Pilih file lain'),
          ),
        ],
      ),
    );
    if (mounted && retry == true) await pick();
  }

  void cancel() {
    serial++;
    cubit.repo.cancel();
    setState(() => busy = null);
  }

  Future<void> scanDocuments() async {
    final scanner = ScannerCubit(cubit.repo);
    final book = await Navigator.push<Book>(
      context,
      MaterialPageRoute(builder: (_) => ScannerScreen(scanner)),
    );
    if (!mounted) return;
    try {
      await cubit.refresh();
      if (mounted && book != null) await open(book);
    } catch (error) {
      await failed(error);
    }
  }

  Widget fileActions() => Wrap(
    alignment: WrapAlignment.center,
    spacing: 12,
    runSpacing: 8,
    children: [
      OutlinedButton.icon(
        onPressed: scanDocuments,
        icon: const Icon(Icons.document_scanner_outlined),
        label: const Text('Pindai'),
      ),
      FilledButton.icon(
        onPressed: pick,
        icon: const Icon(Icons.add),
        label: const Text('Buka file'),
      ),
    ],
  );

  Future<void> pick() async {
    if (busy != null) return;
    final repo = cubit.repo;
    if (!await confirm(
          'Buka file',
          'Baca menyimpan salinan PDF dan DOCX di perangkat ini agar tetap bisa dibaca secara offline. DOC lama dapat dibuka di aplikasi lain.',
          'Pilih file',
        ) ||
        !mounted)
      return;
    final token = ++serial;
    setState(() => busy = 'Membuka file…');
    try {
      final file = await repo.pick();
      if (!mounted || token != serial) {
        if (file != null && file.path.isNotEmpty)
          await File(file.path).delete();
        return;
      }
      if (file == null) return;
      if (file.type == 'doc') {
        final ok = await confirm(
          'Dokumen Word lama',
          'Buka ${file.name} dengan aplikasi lain? Aplikasi yang dipilih mendapat izin baca sementara.',
          'Buka dengan aplikasi lain',
        );
        final opened = await repo.external(ok);
        if (ok && !opened)
          throw const Problem(
            'Tidak ada aplikasi yang dapat membuka DOC. Simpan ulang sebagai DOCX.',
          );
        return;
      }
      setState(() => busy = file.name);
      final prepared = await repo.import(file);
      if (!mounted || token != serial) return;
      await cubit.refresh();
      if (!mounted || token != serial) return;
      setState(() => busy = null);
      await open(prepared.book, prepared.word);
    } catch (e) {
      if (mounted && token == serial) {
        setState(() => busy = null);
        await failed(e);
      }
    } finally {
      if (mounted && token == serial) setState(() => busy = null);
    }
  }

  Future<void> open(Book b, [WordData? word]) async {
    final repo = cubit.repo;
    try {
      if (!await File(b.path).exists())
        throw const Problem(
          'Salinan hilang. Buka kembali file asli untuk memulihkannya.',
        );
      if (!mounted) return;
      final retry = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => ReaderPage(b, repo, word)),
      );
      if (!mounted) return;
      await cubit.refresh();
      if (mounted && retry == true) await pick();
    } catch (e) {
      await failed(e);
    }
  }

  Future<void> change(Book b, {bool delete = false}) async {
    try {
      if (delete) {
        if (!await confirm(
              'Hapus salinan?',
              '${b.name}\n\nProgres dan penanda ikut terhapus. File asli tetap tersimpan.',
              'Hapus',
            ) ||
            !mounted)
          return;
        await cubit.repo.delete(b);
        PaintingBinding.instance.imageCache.clear();
      } else {
        await cubit.repo.favorite(b);
      }
      if (mounted) await cubit.refresh();
    } catch (e) {
      await failed(e);
    }
  }

  Future<void> menu(Book b) async {
    final result = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: FileIcon(b.pdf),
                title: Text(b.name),
                subtitle: Text(
                  '${b.format} · ${bytesLabel(b.size)} · ${b.location.label}',
                ),
              ),
              ListTile(
                leading: Icon(b.star ? Icons.star : Icons.star_border),
                title: Text(b.star ? 'Lepas favorit' : 'Tambahkan ke favorit'),
                onTap: () => Navigator.pop(ctx, 'star'),
              ),
              ListTile(
                textColor: Theme.of(ctx).colorScheme.error,
                leading: const Icon(Icons.delete_outline),
                title: const Text('Hapus salinan'),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && result != null) await change(b, delete: result == 'delete');
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<LibraryCubit, Shelf>(
    builder: (context, s) {
      final books = s.books;
      final c = Theme.of(context).colorScheme;
      if (books == null)
        return Scaffold(
          body: Center(
            child: s.failed
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Pustaka tidak dapat dibuka.'),
                      FilledButton(
                        onPressed: cubit.start,
                        child: const Text('Coba lagi'),
                      ),
                    ],
                  )
                : const CircularProgressIndicator(),
          ),
        );
      if (busy != null)
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (did, _) {
            if (!did) cancel();
          },
          child: Scaffold(
            appBar: AppBar(leading: BackButton(onPressed: cancel)),
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(busy!),
                  TextButton(onPressed: cancel, child: const Text('Batal')),
                ],
              ),
            ),
          ),
        );
      final large = MediaQuery.textScalerOf(context).scale(14) > 20;
      return Scaffold(
        appBar: AppBar(
          toolbarHeight: large ? 84 : 64,
          title: Row(
            children: [
              Icon(
                [
                  Icons.auto_stories_rounded,
                  Icons.star_outline_rounded,
                  Icons.settings_outlined,
                ][tab],
                size: 32,
                color: tab == 0 ? c.primary : c.onSurface,
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  ['Baca', 'Favorit', 'Pengaturan'][tab],
                  style: logo,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          actions: [
            if (tab == 0)
              IconButton(
                tooltip: 'Pengaturan',
                onPressed: () => setState(() => tab = 2),
                icon: const Icon(Icons.settings_outlined),
              ),
          ],
        ),
        body: SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: MediaQuery.sizeOf(context).width >= 600 ? 24 : 16,
            ),
            child: switch (tab) {
              0 => Column(
                children: [
                  Expanded(child: home(books, c)),
                  if (books.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: fileActions(),
                    ),
                ],
              ),
              1 => favorites(books, c),
              _ => SettingsPage(s),
            },
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (v) => setState(() => tab = v),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: 'Beranda',
            ),
            NavigationDestination(
              icon: Icon(Icons.star_outline_rounded),
              selectedIcon: Icon(Icons.star_rounded),
              label: 'Favorit',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'Pengaturan',
            ),
          ],
        ),
      );
    },
  );
  Widget home(List<Book> books, ColorScheme c) {
    if (books.isEmpty)
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_stories_rounded, size: 68, color: c.primary),
              const SizedBox(height: 20),
              const Text(
                'Buka dokumen pertama',
                textAlign: TextAlign.center,
                style: section,
              ),
              const SizedBox(height: 8),
              const Text(
                'PDF dan Word DOCX · Bisa dibaca offline',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              fileActions(),
            ],
          ),
        ),
      );
    final list = books.where((b) => b.matches(search.text, filter)).toList();
    if (bySize) list.sort((a, b) => b.size.compareTo(a.size));
    return ListView.builder(
      padding: const EdgeInsets.only(top: 16, bottom: 12),
      itemCount: 1 + list.length,
      itemBuilder: (ctx, i) {
        if (i == 0)
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Cari dokumen',
                  filled: true,
                  fillColor: c.surfaceContainer,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Bersihkan',
                          onPressed: () => setState(search.clear),
                          icon: const Icon(Icons.close),
                        ),
                  border: OutlineInputBorder(
                    borderSide: BorderSide.none,
                    borderRadius: BorderRadius.circular(36),
                  ),
                ),
              ),
              if (search.text.isEmpty) ...[
                const SizedBox(height: 24),
                const Text('Lanjutkan membaca', style: section),
                const SizedBox(height: 12),
                ResumeCard(books.first, () => open(books.first)),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      bySize ? 'Terbesar' : 'Terbaru',
                      style: section,
                    ),
                  ),
                  if (filter != 'Semua') Text(filter),
                  PopupMenuButton<String>(
                    tooltip: 'Filter dan urutkan',
                    icon: const Icon(Icons.filter_alt_outlined),
                    onSelected: (v) => setState(() {
                      if (v == 'size') {
                        bySize = !bySize;
                      } else {
                        filter = v;
                      }
                    }),
                    itemBuilder: (_) => [
                      for (final f in ['Semua', 'PDF', 'Word'])
                        CheckedPopupMenuItem(
                          value: f,
                          checked: f == filter,
                          child: Text(f),
                        ),
                      CheckedPopupMenuItem(
                        value: 'size',
                        checked: bySize,
                        child: const Text('Ukuran terbesar'),
                      ),
                    ],
                  ),
                ],
              ),
              if (list.isEmpty)
                Center(
                  child: TextButton(
                    onPressed: () => setState(() {
                      search.clear();
                      filter = 'Semua';
                    }),
                    child: const Text('Tidak ada hasil · Hapus filter'),
                  ),
                ),
            ],
          );
        final b = list[i - 1];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: c.surface,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: c.outlineVariant),
              borderRadius: BorderRadius.circular(12),
            ),
            child: ListTile(
              minTileHeight: 72,
              contentPadding: const EdgeInsets.only(left: 10, right: 2),
              horizontalTitleGap: 10,
              onTap: () => open(b),
              leading: FileIcon(b.pdf),
              title: Text(
                b.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: titleStyle,
              ),
              subtitle: Text(
                '${bytesLabel(b.size)} · ${relative(b.opened)}',
                style: meta,
              ),
              trailing: IconButton(
                tooltip: 'Opsi ${b.name}',
                onPressed: () => menu(b),
                icon: Icon(
                  b.star ? Icons.star_rounded : Icons.more_vert_rounded,
                  color: b.star ? Colors.amber.shade700 : null,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget favorites(List<Book> books, ColorScheme c) {
    final list = books.where((b) => b.star && b.matches('', fav)).toList();
    return LayoutBuilder(
      builder: (ctx, box) {
        final width = MediaQuery.sizeOf(context).width;
        final n = width >= 840
            ? 4
            : width >= 600
            ? 3
            : box.maxWidth < 300
            ? 1
            : 2;
        return ListView.builder(
          itemCount: 1 + (list.length / n).ceil(),
          padding: const EdgeInsets.symmetric(vertical: 16),
          itemBuilder: (_, i) {
            if (i == 0)
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    children: [
                      for (final f in ['Semua', 'PDF', 'Word'])
                        ChoiceChip(
                          label: Text(f),
                          selected: f == fav,
                          showCheckmark: false,
                          shape: const StadiumBorder(),
                          selectedColor: c.primary,
                          labelStyle: TextStyle(
                            color: f == fav ? c.onPrimary : c.onSurface,
                          ),
                          onSelected: (_) => setState(() => fav = f),
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  if (list.isEmpty)
                    const Center(
                      child: Text('Belum ada favorit untuk pilihan ini.'),
                    ),
                ],
              );
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: List.generate(n, (j) {
                  final idx = (i - 1) * n + j;
                  if (idx >= list.length) return const Spacer();
                  final b = list[idx];
                  return Expanded(
                    child: FavoriteCard(
                      b,
                      () => open(b),
                      () => menu(b),
                      () => change(b),
                    ),
                  );
                }),
              ),
            );
          },
        );
      },
    );
  }
}
