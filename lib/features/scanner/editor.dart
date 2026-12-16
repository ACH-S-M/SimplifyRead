import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'scan_page.dart';
import 'scanner_cubit.dart';

class ScanEditor extends StatefulWidget {
  const ScanEditor(this.original, this.scanner, {super.key});
  final ScanPage original;
  final ScannerCubit scanner;
  @override
  State<ScanEditor> createState() => _ScanEditorState();
}

class _ScanEditorState extends State<ScanEditor> {
  late final page =
      ScanPage(
          widget.original.source,
          widget.original.width,
          widget.original.height,
          [...widget.original.corners],
        )
        ..preview = widget.original.preview
        ..turns = widget.original.turns
        ..filter = widget.original.filter
        ..mode = widget.scanner.enabled ? widget.original.mode : ScanMode.print;
  bool waiting = false, ignore = false;
  int? handle;
  Offset? start, end;
  String? error;

  bool get valid {
    final points = page.corners;
    for (int i = 0; i < 8; i += 2) {
      final j = (i + 2) % 8, k = (i + 4) % 8;
      final cross =
          (points[j] - points[i]) * (points[k + 1] - points[i + 1]) -
          (points[j + 1] - points[i + 1]) * (points[k] - points[i]);
      if (cross < .002) return false;
    }
    return true;
  }

  Future<void> render() async {
    if (!valid) return;
    setState(() {
      waiting = true;
      error = null;
    });
    try {
      await widget.scanner.processor.render(page, widget.scanner.quality);
    } catch (_) {
      error = 'Gambar gagal diproses. Periksa ruang penyimpanan atau atur ulang sudut.';
    }
    if (mounted) setState(() => waiting = false);
  }

  Widget canvas() {
    final editing = page.raster == null;
    final w = editing ? page.width : page.w, h = editing ? page.height : page.h;
    return LayoutBuilder(
      builder: (context, limits) {
        final scale = min(limits.maxWidth / w, limits.maxHeight / h);
        final size = Size(w * scale, h * scale);
        Offset bounded(Offset p) => Offset(
          p.dx.clamp(0.0, size.width).toDouble(),
          p.dy.clamp(0.0, size.height).toDouble(),
        );
        final points = [
          for (int i = 0; i < 8; i += 2)
            Offset(
              page.corners[i] * size.width,
              page.corners[i + 1] * size.height,
            ),
        ];
        return Center(
          child: SizedBox.fromSize(
            size: size,
            child: GestureDetector(
              onPanDown: (d) {
                final p = d.localPosition;
                if (editing) {
                  handle = points.indexWhere(
                    (point) => (point - p).distance < 34,
                  );
                } else {
                  start = bounded(p);
                }
              },
              onPanUpdate: (d) => setState(() {
                final p = bounded(d.localPosition);
                if (editing) {
                  if (handle == null || handle! < 0) return;
                  page.corners[handle! * 2] = p.dx / size.width;
                  page.corners[handle! * 2 + 1] = p.dy / size.height;
                } else {
                  end = p;
                }
              }),
              onPanEnd: (_) => setState(() {
                if (!editing &&
                    page.mode == ScanMode.mixed &&
                    start != null &&
                    end != null) {
                  final rect = Rect.fromPoints(start!, end!);
                  final box = Box(
                    rect.left / scale,
                    rect.top / scale,
                    rect.right / scale,
                    rect.bottom / scale,
                  );
                  if (rect.width >= 8 && rect.height >= 8) {
                    if (!ignore && page.hands.any(box.overlaps)) {
                      error = 'Area tulisan tangan bertumpuk.';
                    } else {
                      error = null;
                      (ignore ? page.ignored : page.hands).add(box);
                    }
                  }
                }
                start = end = null;
              }),
              child: Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.none,
                children: [
                  Image.file(
                    File(page.raster ?? page.preview),
                    fit: BoxFit.fill,
                    cacheWidth: 1100,
                  ),
                  if (editing) CustomPaint(painter: _Corners(points, valid)),
                  if (!editing && page.mode == ScanMode.mixed) ...[
                    for (final b in [...page.hands, ...page.ignored])
                      area(
                        Rect.fromLTRB(
                          b.left * scale,
                          b.top * scale,
                          b.right * scale,
                          b.bottom * scale,
                        ),
                        page.ignored.contains(b),
                      ),
                    if (start != null && end != null)
                      area(Rect.fromPoints(start!, end!), ignore),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget area(Rect rect, bool ignored) {
    final color = ignored ? Colors.red : Colors.teal;
    return Positioned.fromRect(
      rect: rect,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: color, width: 2),
          color: color.withAlpha(65),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = page.raster == null;
    final enabled = widget.scanner.enabled;
    return Scaffold(
      appBar: AppBar(
        title: Text(editing ? 'Rapikan halaman' : 'Pratinjau halaman'),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: waiting
                    ? const Center(child: CircularProgressIndicator())
                    : canvas(),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .46,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    if (editing) ...[
                      Text(
                        valid
                            ? 'Geser empat sudut mengikuti tepi halaman.'
                            : 'Atur ulang sudut agar tidak bersilangan.',
                      ),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        children: [
                          TextButton.icon(
                            onPressed: waiting
                                ? null
                                : () => setState(
                                    () => page.turns = (page.turns + 1) % 4,
                                  ),
                            icon: const Icon(Icons.rotate_right),
                            label: Text('Putar 90° (${page.turns * 90}°)'),
                          ),
                          TextButton(
                            onPressed: waiting
                                ? null
                                : () => setState(() {
                                    page.corners = [0, 0, 1, 0, 1, 1, 0, 1];
                                    page.turns = page.filter = 0;
                                  }),
                            child: const Text('Reset'),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final option in [
                            'Asli',
                            'Abu-abu',
                            'Hitam putih',
                          ].asMap().entries)
                            ChoiceChip(
                              label: Text(option.value),
                              selected: page.filter == option.key,
                              onSelected: waiting
                                  ? null
                                  : (_) => setState(
                                      () => page.filter = option.key,
                                    ),
                            ),
                        ],
                      ),
                      FilledButton(
                        onPressed: waiting || !valid ? null : render,
                        child: const Text('Terapkan & tinjau'),
                      ),
                    ] else ...[
                      if (enabled)
                        Wrap(
                          spacing: 6,
                          children: [
                            for (final mode in ScanMode.values)
                              ChoiceChip(
                                label: Text(mode.label),
                                selected: page.mode == mode,
                                onSelected: (_) => setState(() {
                                  page.mode = mode;
                                  page.hands.clear();
                                  page.ignored.clear();
                                }),
                              ),
                          ],
                        ),
                      if (enabled && page.mode == ScanMode.mixed) ...[
                        const Text('Seret pada gambar untuk menandai area.'),
                        Wrap(
                          spacing: 8,
                          children: [
                            ChoiceChip(
                              label: Text(
                                'Tulisan tangan (${page.hands.length})',
                              ),
                              selected: !ignore,
                              onSelected: (_) => setState(() => ignore = false),
                            ),
                            ChoiceChip(
                              label: Text('Abaikan (${page.ignored.length})'),
                              selected: ignore,
                              onSelected: (_) => setState(() => ignore = true),
                            ),
                            IconButton(
                              tooltip: 'Hapus area terakhir',
                              onPressed:
                                  (ignore ? page.ignored : page.hands).isEmpty
                                  ? null
                                  : () => setState(() {
                                      (ignore ? page.ignored : page.hands)
                                          .removeLast();
                                    }),
                              icon: const Icon(Icons.undo),
                            ),
                          ],
                        ),
                      ],
                      Wrap(
                        spacing: 12,
                        children: [
                          OutlinedButton(
                            onPressed: () => setState(() {
                              page.raster = null;
                              page.hands.clear();
                              page.ignored.clear();
                            }),
                            child: const Text('Atur lagi'),
                          ),
                          FilledButton(
                            onPressed:
                                enabled &&
                                    page.mode == ScanMode.mixed &&
                                    page.hands.isEmpty
                                ? null
                                : () {
                                    page.revision =
                                        widget.original.revision + 1;
                                    Navigator.pop(context, page);
                                  },
                            child: const Text('Gunakan halaman'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Corners extends CustomPainter {
  _Corners(this.points, this.valid);
  final List<Offset> points;
  final bool valid;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..addPolygon(points, true);
    final outside = Path()..addRect(Offset.zero & size);
    canvas.drawPath(
      Path.combine(PathOperation.difference, outside, path),
      Paint()..color = Colors.black45,
    );
    final color = valid ? const Color(0xff00796b) : Colors.red;
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = color,
    );
    for (final point in points) {
      canvas.drawCircle(point, 10, Paint()..color = Colors.white);
      canvas.drawCircle(point, 7, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_Corners old) => true;
}
