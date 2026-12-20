import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../library/local_repository.dart';
import 'editor.dart';
import 'review.dart';
import 'scan_page.dart';
import 'scanner_cubit.dart';

String defaultScanName(DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  return 'Pindai-${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}.pdf';
}

class ScannerScreen extends StatefulWidget {
  const ScannerScreen(this.scanner, {super.key});
  final ScannerCubit scanner;
  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  ScannerCubit get scan => widget.scanner;
  List<ScanPage> get pages => scan.pages;
  final name = TextEditingController(text: defaultScanName(DateTime.now()));
  bool exporting = false;
  Book? saved;
  String? message;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && pages.isEmpty) source('recover');
    });
  }

  @override
  void dispose() {
    name.dispose();
    scan.close();
    super.dispose();
  }

  Future<bool> confirm(String title, String body, String label) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Kembali'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(label),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> back() async {
    if (scan.busy != null) {
      if (saved == null) scan.cancel();
      return;
    }
    if (exporting && saved == null) {
      setState(() => exporting = false);
      return;
    }
    if (saved == null &&
        pages.isNotEmpty &&
        !await confirm(
          'Buang draf?',
          'Foto dan koreksi dalam draf akan dihapus.',
          'Buang',
        )) {
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  Future<bool> run(String label, Future<void> Function() action) async {
    if (scan.busy != null) return false;
    scan.cancelled = false;
    scan.busy = label;
    message = null;
    scan.notify();
    try {
      await action();
      scan.check();
      return true;
    } on Cancelled {
      message = 'Dibatalkan. Draf tetap tersedia.';
    } catch (e) {
      message = e is PlatformException && e.code != 'space'
          ? 'Gagal memproses gambar. Pilih JPG atau PNG lain atau coba lagi.'
          : explain(e);
    } finally {
      scan.busy = null;
      scan.notify();
    }
    return false;
  }

  Future<void> source(String type, [int? index]) async {
    if (index != null && !await discard(pages[index])) return;
    final first = index ?? pages.length;
    ScanPage? replacement;
    var count = 0;
    final ok = await run('Menyiapkan gambar…', () async {
      final selected = await scan.images.pick(type, index == null);
      scan.check();
      count = selected.length;
      if (selected.isEmpty) return;
      if (index != null) {
        replacement = selected.first;
      } else {
        pages.addAll(selected);
      }
    });
    if (!mounted) return;
    if (!ok && type == 'camera' && !scan.cancelled) {
      if (await confirm(
            'Kamera tidak tersedia',
            'Pilih foto dari galeri perangkat.',
            'Galeri',
          ) &&
          mounted) {
        await source('gallery', index);
      }
      return;
    }
    if (ok && count > 0) await edit(first, replacement: replacement);
  }

  void showRetakeSheet(int index) {
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Wrap(
            children: [
              for (final type in ['camera', 'gallery'])
                ListTile(
                  title: Text(type == 'camera' ? 'Kamera' : 'Galeri'),
                  onTap: () {
                    Navigator.pop(context);
                    source(type, index);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool> discard(ScanPage page) async =>
      page.parts.isEmpty ||
      await confirm(
        'Ulangi OCR halaman ini?',
        'Hasil OCR dan koreksi halaman ini akan hilang bila perubahan diterapkan.',
        'Lanjutkan',
      );

  Future<void> edit(int i, {ScanPage? replacement}) async {
    if (!mounted) return;
    final outcome = await Navigator.push<ScanEditorOutcome>(
      context,
      MaterialPageRoute(
        builder: (_) => ScanEditor(replacement ?? pages[i], scan),
      ),
    );
    if (!mounted || outcome == null) return;
    if (outcome.retake) {
      showRetakeSheet(i);
      return;
    }
    if (outcome.page != null) {
      if (replacement == null &&
          !outcome.page!.inheritReview(pages[i]) &&
          !await discard(pages[i])) {
        return;
      }
      if (!mounted) return;
      setState(() {
        pages[i] = outcome.page!;
      });
    }
  }

  Future<void> quality(Quality value) async {
    if (scan.quality == value) return;
    if (pages.any((p) => p.parts.isNotEmpty) &&
        !await confirm(
          'Ubah resolusi?',
          'OCR semua halaman akan diulang dan koreksi akan hilang.',
          'Ubah',
        )) {
      return;
    }
    scan.qualityChanged(value);
  }

  Future<void> read({int? only}) async {
    if (only != null && !await discard(pages[only])) return;
    for (final i
        in only == null ? List.generate(pages.length, (i) => i) : [only]) {
      if (!pages[i].cornersAmbiguous) continue;
      await edit(i);
      if (!mounted || pages[i].cornersAmbiguous) return;
    }
    final success = await run('Menyiapkan halaman…', () async {
      try {
        for (final p in only == null ? pages : [pages[only]]) {
          scan.check();
          await scan.read(p, retry: only != null);
        }
      } finally {
        if (scan.enabled) await scannerChannel.invokeMethod<void>('release');
      }
    });
    if (!success || !mounted) return;
    if (only != null) {
      await review(only);
      return;
    }
    setState(() => exporting = true);
  }

  Future<void> review(int index) async {
    final outcome = await Navigator.push<ReviewOutcome>(
      context,
      MaterialPageRoute(builder: (_) => ReviewPage(pages[index], index + 1)),
    );
    if (!mounted) return;
    setState(() {});
    if (outcome?.retake == true) {
      showRetakeSheet(index);
    }
  }

  int get withText => pages.where((p) => p.finalText.isNotEmpty).length;
  int get pending =>
      pages.expand((p) => p.parts).where((p) => p.pending).length;
  int get skipped =>
      pages.expand((p) => p.parts).where((p) => p.skipped).length;
  int get riskyPages => pages.where((p) => p.hasRisk).length;
  String get summary {
    if (!scan.enabled) return '${pages.length} halaman · PDF gambar';
    final parts = [
      '$withText dari ${pages.length} halaman berteks',
      '$pending perlu diperiksa',
      '$skipped dilewati',
      if (riskyPages > 0) '$riskyPages halaman kurang jelas',
    ];
    return parts.join(' · ');
  }

  Future<void> save() async {
    var title = name.text
        .trim()
        .replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')
        .trim();
    if (title.isEmpty ||
        title.length > 110 ||
        title.startsWith('.') ||
        RegExp(r'[\\/:*?"<>|\x00-\x1f]').hasMatch(title)) {
      setState(
        () => message = 'Masukkan nama file yang valid, maksimal 110 karakter.',
      );
      return;
    }
    title = '$title.pdf';
    if (scan.enabled &&
        (withText < pages.length ||
            pending + skipped > 0 ||
            riskyPages > 0 ||
            pages.any((p) => p.status == Recognition.failed))) {
      if (!await confirm(
        'Lanjutkan ekspor?',
        'Hasil parsial · $summary'
            '${pending > 0 ? '\nBagian yang belum dikonfirmasi hanya disimpan sebagai gambar.' : ''}',
        'Simpan PDF',
      )) {
        return;
      }
    }
    await run('Membuat PDF…', () async {
      saved = await scan.export(title);
      await scannerChannel.invokeMethod<void>('clean');
    });
  }

  Future<void> send(String action) async {
    await run('Menyiapkan salinan…', () async {
      final ok = await scannerChannel.invokeMethod<bool>(action, {
        'path': saved!.path,
        'name': saved!.name,
      });
      if (action == 'save' && ok == true) message = 'Salinan tersimpan.';
    });
  }

  Widget sources([int? index]) => Wrap(
    alignment: WrapAlignment.center,
    spacing: 12,
    runSpacing: 8,
    children: [
      FilledButton.icon(
        onPressed: () => source('camera', index),
        icon: const Icon(Icons.photo_camera_outlined),
        label: const Text('Kamera'),
      ),
      OutlinedButton.icon(
        onPressed: () => source('gallery', index),
        icon: const Icon(Icons.photo_library_outlined),
        label: const Text('Galeri'),
      ),
    ],
  );

  Widget card(int i) {
    final p = pages[i];
    final reviewCount = p.parts.where((s) => s.pending).length;
    final status = switch (p.status) {
      Recognition.pending => 'Belum diproses',
      Recognition.empty => 'Teks tidak ditemukan',
      Recognition.failed => 'Mesin gagal · Coba lagi atau ketik manual',
      Recognition.ready =>
        p.text.isEmpty
            ? 'Tanpa teks'
            : reviewCount > 0
            ? '$reviewCount bagian perlu diperiksa'
            : 'Siap diekspor',
    };
    return Card(
      key: ValueKey(p.id),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                InkWell(
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (context) => Dialog(
                      child: InteractiveViewer(
                        maxScale: 8,
                        child: Image.file(
                          File(p.raster ?? p.preview),
                          filterQuality: p.binaryRaster == true
                              ? FilterQuality.none
                              : FilterQuality.medium,
                        ),
                      ),
                    ),
                  ),
                  child: Image.file(
                    File(p.raster ?? p.preview),
                    width: 72,
                    height: 88,
                    cacheWidth: 180,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Halaman ${i + 1}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text('Bayangan: ${p.shadowMode.label}'),
                      if (p.cornersAmbiguous) const Text('Periksa tepi kertas'),
                      if (p.locked.isNotEmpty)
                        Text('${p.locked.length} area asli terkunci'),
                      if (scan.enabled) Text('${p.mode.label} · $status'),
                      if (p.hasRisk)
                        Text(
                          'Tulisan di bagian ini kurang jelas',
                          style: TextStyle(color: Colors.amber.shade900),
                        ),
                      if (exporting && scan.enabled && p.text.isNotEmpty)
                        Text(
                          p.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (!exporting)
                  ReorderableDragStartListener(
                    index: i,
                    child: const SizedBox.square(
                      dimension: 48,
                      child: Icon(Icons.drag_handle),
                    ),
                  ),
              ],
            ),
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                if (!exporting) ...[
                  IconButton(
                    tooltip: 'Naik',
                    onPressed: i == 0 ? null : () => scan.move(i, i - 1),
                    icon: const Icon(Icons.arrow_upward),
                  ),
                  IconButton(
                    tooltip: 'Turun',
                    onPressed: i == pages.length - 1
                        ? null
                        : () => scan.move(i, i + 1),
                    icon: const Icon(Icons.arrow_downward),
                  ),
                  IconButton(
                    tooltip: 'Edit halaman',
                    onPressed: () => edit(i),
                    icon: const Icon(Icons.tune),
                  ),
                  IconButton(
                    tooltip: 'Ganti foto',
                    onPressed: () => showRetakeSheet(i),
                    icon: const Icon(Icons.swap_horiz),
                  ),
                  IconButton(
                    tooltip: 'Hapus halaman',
                    onPressed: () async {
                      if (await confirm(
                            'Hapus halaman ${i + 1}?',
                            'Foto akan dikeluarkan dari draf.',
                            'Hapus',
                          ) &&
                          mounted) {
                        setState(() => pages.removeAt(i));
                      }
                    },
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
                if (scan.enabled && p.status != Recognition.pending) ...[
                  TextButton(
                    onPressed: () => review(i),
                    child: const Text('Tinjau teks'),
                  ),
                  TextButton(
                    onPressed: () => read(only: i),
                    child: const Text('Ulangi OCR'),
                  ),
                ],
                if (exporting && p.hasRisk)
                  TextButton(
                    onPressed: () => showRetakeSheet(i),
                    child: const Text('Foto ulang'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget options() => Column(
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Kenali teks (OCR)'),
        subtitle: const Text(
          'OCR dan PDF hitam putih. Matikan OCR untuk gambar berwarna.',
        ),
        value: scan.enabled,
        onChanged: (v) => setState(() => scan.enabled = v),
      ),
      Wrap(
        spacing: 6,
        children: [
          for (final q in Quality.values)
            ChoiceChip(
              label: Text(q.label),
              selected: scan.quality == q,
              onSelected: (_) => quality(q),
            ),
        ],
      ),
      const SizedBox(height: 12),
      sources(),
      const SizedBox(height: 12),
    ],
  );

  Widget content() {
    if (scan.busy != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 20),
            Text(
              scan.busy!,
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            if (!scan.committing && saved == null)
              TextButton(onPressed: scan.cancel, child: const Text('Batal')),
          ],
        ),
      );
    }
    if (saved != null) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Icon(
            Icons.check_circle_outline,
            size: 72,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(height: 16),
          Text(
            saved!.name,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: () => Navigator.pop(context, saved),
            child: const Text('Buka PDF'),
          ),
          OutlinedButton(
            onPressed: () => send('save'),
            child: const Text('Simpan salinan ke perangkat'),
          ),
          TextButton(
            onPressed: () => send('share'),
            child: const Text('Bagikan'),
          ),
        ],
      );
    }
    if (pages.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            children: [
              Icon(
                Icons.document_scanner_outlined,
                size: 72,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Text(
                'Pindai dokumen',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              const Text('Foto JPG atau PNG · Diproses di perangkat'),
              const SizedBox(height: 24),
              sources(),
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: exporting
              ? ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(labelText: 'Nama PDF'),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final a4 in [true, false])
                          ChoiceChip(
                            label: Text(a4 ? 'A4' : 'Ikuti gambar'),
                            selected: scan.a4 == a4,
                            onSelected: (_) => setState(() => scan.a4 = a4),
                          ),
                      ],
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Sertakan lapisan teks PDF'),
                      subtitle: const Text(
                        'Matikan untuk menyimpan gambar saja',
                      ),
                      value: scan.enabled,
                      onChanged: pages.every((p) => p.binaryRaster != false)
                          ? (v) => setState(() => scan.enabled = v)
                          : null,
                    ),
                    Text(summary),
                    for (int i = 0; i < pages.length; i++) card(i),
                  ],
                )
              : ReorderableListView.builder(
                  header: options(),
                  padding: const EdgeInsets.all(12),
                  buildDefaultDragHandles: false,
                  itemCount: pages.length,
                  itemBuilder: (_, i) => card(i),
                  onReorderItem: scan.move,
                ),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: exporting ? save : () => read(),
              child: Text(
                exporting
                    ? (scan.enabled ? 'Simpan PDF' : 'Simpan gambar saja')
                    : scan.enabled
                    ? 'Proses OCR & tinjau'
                    : 'Pratinjau PDF',
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<ScannerCubit, int>(
    bloc: scan,
    builder: (context, _) => PopScope<Book>(
      canPop: false,
      onPopInvokedWithResult: (did, _) {
        if (!did) back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: back),
          title: Text(
            saved != null
                ? 'Tersimpan di koleksi'
                : exporting
                ? 'Tinjau & ekspor'
                : pages.isEmpty
                ? 'Pindai'
                : 'Susun halaman',
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (message != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(message!),
                ),
              Expanded(child: content()),
            ],
          ),
        ),
      ),
    ),
  );
}
