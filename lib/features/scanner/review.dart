import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'scan_page.dart';

class ReviewOutcome {
  const ReviewOutcome({this.retake = false});
  final bool retake;
}

class ReviewPage extends StatefulWidget {
  const ReviewPage(this.page, this.number, {super.key});
  final ScanPage page;
  final int number;
  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  ScanPage get page => widget.page;
  final fieldVersions = <Object, int>{};

  Widget crop(Box box, {bool original = false}) {
    final safeW = box.width <= 0 ? 1.0 : box.width;
    final safeH = box.height <= 0 ? 1.0 : box.height;
    return AspectRatio(
      aspectRatio: (safeW / safeH).clamp(0.4, 16.0),
      child: LayoutBuilder(
        builder: (context, size) {
          final scale = size.maxWidth / safeW;
          return ClipRect(
            child: Stack(
              children: [
                Positioned(
                  left: -box.left * scale,
                  top: -box.top * scale,
                  width: page.w * scale,
                  height: page.h * scale,
                  child: Image.file(
                    File(
                      original
                          ? page.workingSource!
                          : page.raster ?? page.workingSource ?? page.preview,
                    ),
                    fit: BoxFit.fill,
                    filterQuality: original
                        ? FilterQuality.medium
                        : FilterQuality.none,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void openPageZoom() {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: InteractiveViewer(
          maxScale: 8,
          child: Image.file(
            File(page.raster ?? page.workingSource ?? page.preview),
            filterQuality: FilterQuality.none,
          ),
        ),
      ),
    );
  }

  Future<void> split(int index) async {
    final part = page.parts[index];
    double fraction = .5;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Pisah baris'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Tentukan batas dua baris. Ketik ulang teks kedua potongan.',
                ),
                Stack(
                  children: [
                    crop(part.box),
                    Positioned.fill(
                      child: Align(
                        alignment: Alignment(0, 2 * fraction - 1),
                        child: const Divider(color: Colors.red, thickness: 2),
                      ),
                    ),
                  ],
                ),
                Slider(
                  min: .1,
                  max: .9,
                  value: fraction,
                  onChanged: (value) => update(() => fraction = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Pisah'),
            ),
          ],
        ),
      ),
    );
    if (mounted && ok == true) setState(() => page.split(index, fraction));
  }

  Widget item(int index) {
    final part = page.parts[index];
    final showStatus = part.reviewRequired || part.skipped;
    final statusLabel = part.skipped
        ? 'Dihapus dari teks (piksel foto utuh)'
        : part.confirmed
        ? 'Dikonfirmasi'
        : 'Perlu diperiksa';
    return Card(
      key: ObjectKey(part.id),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showStatus) ...[
              Text(
                part.note != null && !part.skipped && !part.confirmed
                    ? '$statusLabel · ${part.note}'
                    : statusLabel,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 6),
            ],
            // PRD §3.5: Tampilkan potongan gambar saat pengguna meninjau kata atau baris.
            if (page.w > 0 &&
                page.h > 0 &&
                part.box.width > 0 &&
                part.box.height > 0) ...[
              InkWell(
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (context) => Dialog(
                    child: InteractiveViewer(
                      maxScale: 8,
                      child: Center(child: crop(part.box)),
                    ),
                  ),
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: part.hand ? 160 : 72),
                  child: Center(child: crop(part.box)),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (part.alternative != null && !part.skipped) ...[
              if (page.workingSource != null && page.w > 0)
                Row(
                  children: [
                    for (final original in [true, false])
                      Expanded(
                        child: Column(
                          children: [
                            Text(original ? 'Asli' : 'Hasil'),
                            crop(part.box, original: original),
                          ],
                        ),
                      ),
                  ],
                ),
              Wrap(
                spacing: 8,
                children: [
                  for (final value in [part.raw, part.alternative!])
                    ActionChip(
                      label: Text(value),
                      onPressed: () => setState(() {
                        fieldVersions[part.id] =
                            (fieldVersions[part.id] ?? 0) + 1;
                        part.correction = value;
                        part.confirmed = true;
                      }),
                    ),
                ],
              ),
            ],
            TextFormField(
              key: ValueKey(fieldVersions[part.id] ?? 0),
              initialValue: part.correction ?? part.raw,
              enabled: !part.skipped,
              decoration: InputDecoration(
                labelText: part.hand
                    ? 'Baris ${index + 1}'
                    : 'Kata ${index + 1}',
              ),
              onChanged: (value) => setState(() {
                part.correction = value;
                part.confirmed = false;
              }),
            ),
            Wrap(
              children: [
                if (part.reviewRequired)
                  TextButton(
                    onPressed: part.skipped || part.text.isEmpty
                        ? null
                        : () =>
                              setState(() => part.confirmed = !part.confirmed),
                    child: Text(part.confirmed ? 'Tinjau lagi' : 'Konfirmasi'),
                  ),
                // PRD §3.5 & B06: Izinkan menghapus hasil palsu tanpa menghapus piksel foto.
                TextButton(
                  onPressed: () => setState(() {
                    part.skipped = !part.skipped;
                    part.confirmed = false;
                  }),
                  child: Text(
                    part.skipped
                        ? 'Pulihkan'
                        : part.hand
                        ? 'Lewati'
                        : 'Hapus hasil',
                  ),
                ),
                if (part.hand) ...[
                  TextButton(
                    onPressed: () => split(index),
                    child: const Text('Pisah'),
                  ),
                  if (index + 1 < page.parts.length &&
                      page.parts[index + 1].hand)
                    TextButton(
                      onPressed: () => setState(() => page.merge(index)),
                      child: const Text('Gabung'),
                    ),
                  for (final delta in [-1, 1])
                    IconButton(
                      tooltip: delta < 0 ? 'Naik' : 'Turun',
                      icon: Icon(
                        delta < 0 ? Icons.arrow_upward : Icons.arrow_downward,
                      ),
                      onPressed:
                          index + delta < 0 ||
                              index + delta >= page.parts.length
                          ? null
                          : () => setState(() {
                              page.parts.insert(
                                index + delta,
                                page.parts.removeAt(index),
                              );
                            }),
                    ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('Tinjau halaman ${widget.number}'),
      actions: [
        IconButton(
          tooltip: 'Salin teks',
          icon: const Icon(Icons.copy),
          onPressed: page.finalText.isEmpty
              ? null
              : () async {
                  await Clipboard.setData(ClipboardData(text: page.finalText));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Teks disalin')),
                    );
                  }
                },
        ),
      ],
    ),
    body: ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: page.parts.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            children: [
              SizedBox(
                height: 180,
                child: InteractiveViewer(
                  maxScale: 8,
                  child: Image.file(
                    File(page.raster ?? page.workingSource ?? page.preview),
                    filterQuality: FilterQuality.none,
                  ),
                ),
              ),
              if (page.hasRisk)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withAlpha(40),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.amber.shade700),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Tulisan di bagian ini kurang jelas',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton.icon(
                            onPressed: openPageZoom,
                            icon: const Icon(Icons.zoom_in),
                            label: const Text('Perbesar'),
                          ),
                          TextButton.icon(
                            onPressed: () => Navigator.pop(
                              context,
                              const ReviewOutcome(retake: true),
                            ),
                            icon: const Icon(Icons.photo_camera_outlined),
                            label: const Text('Foto ulang'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (page.status == Recognition.failed &&
                  page.mode == ScanMode.print)
                const Text(
                  'OCR gagal. Kembali dan pilih Ulangi OCR atau ekspor sebagai gambar.',
                ),
              if (page.status == Recognition.failed &&
                  page.mode != ScanMode.print)
                const Text(
                  'Mesin lokal gagal. Ketik transkripsi atau kembali untuk mencoba lagi.',
                ),
              if (page.status == Recognition.empty)
                const Text('Teks tidak ditemukan.'),
            ],
          );
        }
        return item(i - 1);
      },
    ),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.all(12),
      child: FilledButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Selesai meninjau'),
      ),
    ),
  );
}
