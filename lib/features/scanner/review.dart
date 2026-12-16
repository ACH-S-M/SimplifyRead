import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'scan_page.dart';

class ReviewPage extends StatefulWidget {
  const ReviewPage(this.page, this.number, {super.key});
  final ScanPage page;
  final int number;
  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  ScanPage get page => widget.page;

  Widget crop(Box box) {
    return AspectRatio(
      aspectRatio: box.width / box.height,
      child: LayoutBuilder(
        builder: (context, size) {
          final scale = size.maxWidth / box.width;
          return ClipRect(
            child: Stack(
              children: [
                Positioned(
                  left: -box.left * scale,
                  top: -box.top * scale,
                  width: page.w * scale,
                  height: page.h * scale,
                  child: Image.file(File(page.raster!), fit: BoxFit.fill),
                ),
              ],
            ),
          );
        },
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
    return Card(
      key: ObjectKey(part.id),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (part.hand) ...[
              Text(
                part.skipped
                    ? 'Dilewati'
                    : part.confirmed
                    ? 'Dikonfirmasi'
                    : 'Perlu diperiksa',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              InkWell(
                onTap: () => showDialog(
                  context: context,
                  builder: (context) => Dialog(
                    child: InteractiveViewer(
                      maxScale: 8,
                      child: Center(child: crop(part.box)),
                    ),
                  ),
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 160),
                  child: Center(child: crop(part.box)),
                ),
              ),
            ],
            TextFormField(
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
            if (part.hand)
              Wrap(
                children: [
                  TextButton(
                    onPressed: part.skipped || part.text.isEmpty
                        ? null
                        : () =>
                              setState(() => part.confirmed = !part.confirmed),
                    child: Text(part.confirmed ? 'Tinjau lagi' : 'Konfirmasi'),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      part.skipped = !part.skipped;
                      part.confirmed = false;
                    }),
                    child: Text(part.skipped ? 'Pulihkan' : 'Lewati'),
                  ),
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
          onPressed: page.text.isEmpty
              ? null
              : () async {
                  await Clipboard.setData(ClipboardData(text: page.text));
                  if (context.mounted)
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Teks disalin')),
                    );
                },
        ),
      ],
    ),
    body: ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: page.parts.length + 1,
      itemBuilder: (context, i) {
        if (i == 0)
          return Column(
            children: [
              SizedBox(
                height: 180,
                child: InteractiveViewer(
                  maxScale: 8,
                  child: Image.file(File(page.raster!)),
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
