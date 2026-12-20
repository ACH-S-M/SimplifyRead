import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'scan_page.dart';
import 'scanner_cubit.dart';

class ScanEditorOutcome {
  const ScanEditorOutcome({this.page, this.retake = false});
  final ScanPage? page;
  final bool retake;
}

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
        ..cornersAmbiguous = widget.original.cornersAmbiguous
        ..boundaryHint = widget.original.boundaryHint
        ..turns = widget.original.turns
        ..binaryRaster = widget.original.binaryRaster
        ..shadowMode = widget.original.shadowMode
        ..appliedShadowMode = widget.original.appliedShadowMode
        ..fallbackApplied = widget.original.fallbackApplied
        ..workingSource = widget.original.workingSource
        ..raster = widget.original.raster
        ..rgb = widget.original.rgb
        ..locked.addAll(widget.original.locked)
        ..w = widget.original.w
        ..h = widget.original.h
        ..renderedEdge = widget.original.renderedEdge
        ..riskRegions = [...widget.original.riskRegions]
        ..debugLayers = kDebugMode && widget.original.debugLayers != null
            ? DebugLayers(
                polygon: widget.original.debugLayers!.polygon,
                background: widget.original.debugLayers!.background,
                shadowMap: widget.original.debugLayers!.shadowMap,
                ocrInput: widget.original.debugLayers!.ocrInput,
              )
            : null
        ..mode = widget.scanner.enabled ? widget.original.mode : ScanMode.print
        ..hands.addAll(widget.original.hands)
        ..ignored.addAll(widget.original.ignored);

  @override
  void initState() {
    super.initState();
    if (page.raster != null &&
        page.binaryRaster != null &&
        page.binaryRaster != widget.scanner.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) render(reuseWorking: true);
      });
    }
  }

  bool restoring = false;
  void Function()? rollback;
  bool waiting = false, ignore = false, comparingSource = false;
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

  void cancelRender() {
    if (!waiting) return;
    page.revision++;
    rollback?.call();
    rollback = null;
    scannerChannel.invokeMethod<void>('cancel').catchError((_) {});
    setState(() {
      waiting = false;
      error = 'Pemrosesan dibatalkan.';
    });
  }

  Future<void> render({bool reuseWorking = false}) async {
    if (!valid) return;
    page.revision++;
    final version = page.revision;
    setState(() {
      waiting = true;
      comparingSource = false;
      error = null;
    });
    try {
      await widget.scanner.processor.render(
        page,
        widget.scanner.quality,
        binary: widget.scanner.enabled,
        force: true,
        reuseWorking: reuseWorking,
        deletePrevious: false,
        targetEdge: min(
          widget.scanner.quality.edge,
          PageProcessor.previewMaxEdge,
        ),
      );
    } on PlatformException catch (e) {
      if (page.revision != version) return;
      if (e.code == 'cancelled') {
        error = 'Pemrosesan dibatalkan.';
      } else {
        error = 'Gambar gagal diproses. Periksa ruang penyimpanan atau atur ulang sudut.';
      }
    } catch (_) {
      if (page.revision != version) return;
      error = 'Gambar gagal diproses. Periksa ruang penyimpanan atau atur ulang sudut.';
    }
    if (mounted && page.revision == version) {
      if (error != null) rollback?.call();
      rollback = null;
      setState(() => waiting = false);
    }
  }

  Future<void> updateAppearance(ShadowMode shadow) async {
    if (waiting) return;
    final priorMode = page.shadowMode;
    if (page.raster != null) {
      rollback = () {
        page.shadowMode = priorMode;
      };
    }
    page.shadowMode = shadow;
    if (page.raster == null) {
      setState(() {});
    } else {
      await render(reuseWorking: page.workingSource != null);
    }
  }

  Future<void> restoreSource() => updateAppearance(ShadowMode.off);

  Future<void> changeLock(Box? box) async {
    if (waiting) return;
    error = null;
    if (box == null) {
      if (page.locked.isEmpty) return;
      final last = page.locked.removeLast();
      rollback = () => page.locked.add(last);
    } else {
      page.locked.add(box);
      rollback = () => page.locked.removeLast();
    }
    restoring = false;
    await render(reuseWorking: true);
  }

  Widget detail(String path, Box b) => AspectRatio(
    aspectRatio: b.width * page.w / (b.height * page.h),
    child: LayoutBuilder(
      builder: (context, size) {
        final w = size.maxWidth / b.width, h = size.maxHeight / b.height;
        return Stack(
          children: [
            Positioned(
              left: -w * b.left,
              top: -h * b.top,
              width: w,
              height: h,
              child: Image.file(
                File(path),
                fit: BoxFit.fill,
                filterQuality: FilterQuality.none,
              ),
            ),
          ],
        );
      },
    ),
  );

  Future<void> compareRegion(Box box) async {
    final use = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Pulihkan tulisan'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final original in [true, false]) ...[
                  Text(original ? 'Asli' : 'Hasil'),
                  SizedBox(
                    height: 140,
                    child: Center(
                      child: detail(
                        original ? page.workingSource! : page.raster!,
                        box,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Gunakan area asli'),
          ),
        ],
      ),
    );
    if (mounted && use == true) await changeLock(box);
  }

  Future<void> recrop() async {
    if (page.locked.isNotEmpty) {
      final reset = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Atur ulang batas halaman?'),
          content: const Text(
            'Posisi tulisan akan berubah. Pilih ulang area pemulihan setelah mengatur batas.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Atur ulang'),
            ),
          ],
        ),
      );
      if (!mounted || reset != true) return;
    }
    setState(() {
      page.raster = page.rgb = page.workingSource = null;
      page.renderedEdge = 0;
      page.riskRegions = [];
      page.fallbackApplied = restoring = comparingSource = false;
      page.locked.clear();
      page.hands.clear();
      page.ignored.clear();
    });
  }

  void openZoomPreview() {
    final path = comparingSource
        ? (page.workingSource ?? page.raster ?? page.preview)
        : (page.raster ?? page.preview);
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppBar(
              title: const Text('Perbesar pratinjau'),
              automaticallyImplyLeading: false,
              actions: [
                IconButton(
                  tooltip: 'Tutup',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Flexible(
              child: InteractiveViewer(
                maxScale: 8,
                minScale: 1,
                child: Image.file(
                  File(path),
                  filterQuality: page.binaryRaster == true && !comparingSource
                      ? FilterQuality.none
                      : FilterQuality.medium,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void openDebugInspector() {
    if (!kDebugMode) return;
    final layers = page.debugLayers;
    if (layers == null || !layers.hasAny) return;
    final entries = <(String, String)>[
      if (layers.polygon?.isNotEmpty == true) ('Poligon', layers.polygon!),
      if (layers.background?.isNotEmpty == true)
        ('Estimasi latar', layers.background!),
      if (layers.shadowMap?.isNotEmpty == true)
        ('Peta bayangan', layers.shadowMap!),
      if (layers.ocrInput?.isNotEmpty == true)
        ('Masukan OCR', layers.ocrInput!),
    ];
    if (entries.isEmpty) return;
    var active = 0;
    showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Inspeksi debug lokal',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Tutup',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final (i, entry) in entries.indexed)
                      ChoiceChip(
                        label: Text(entry.$1),
                        selected: active == i,
                        onSelected: (_) => setLocal(() => active = i),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: InteractiveViewer(
                    maxScale: 6,
                    child: Image.file(File(entries[active].$2)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _loupe(Offset point, Size canvasSize) {
    const double loupeSize = 104;
    const double zoom = 2.5;
    final showOnRight = point.dx < canvasSize.width / 2;
    final left = showOnRight
        ? (canvasSize.width - loupeSize - 8).clamp(0.0, canvasSize.width)
        : 8.0;
    final top = point.dy > loupeSize + 24
        ? 8.0
        : canvasSize.height - loupeSize - 8;
    return Positioned(
      left: left,
      top: top.clamp(0.0, max(0.0, canvasSize.height - loupeSize)),
      width: loupeSize,
      height: loupeSize,
      child: IgnorePointer(
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: valid ? const Color(0xff155e75) : Colors.red,
              width: 3,
            ),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
          ),
          child: ClipOval(
            child: Stack(
              children: [
                Positioned(
                  left: loupeSize / 2 - point.dx * zoom,
                  top: loupeSize / 2 - point.dy * zoom,
                  width: canvasSize.width * zoom,
                  height: canvasSize.height * zoom,
                  child: Image.file(File(page.preview), fit: BoxFit.fill),
                ),
                Center(
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: valid ? const Color(0xff155e75) : Colors.red,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget canvas() {
    final editing = page.raster == null;
    final w = editing ? page.width : page.w, h = editing ? page.height : page.h;
    final activePath = editing
        ? page.preview
        : (comparingSource && page.workingSource != null
              ? page.workingSource!
              : page.raster!);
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
        final canHoldCompare = !editing && page.workingSource != null;
        return Center(
          child: SizedBox.fromSize(
            size: size,
            child: GestureDetector(
              onLongPressStart: canHoldCompare && page.mode != ScanMode.mixed
                  ? (_) => setState(() => comparingSource = true)
                  : null,
              onLongPressEnd: canHoldCompare && page.mode != ScanMode.mixed
                  ? (_) => setState(() => comparingSource = false)
                  : null,
              key: const ValueKey('scanner-page-canvas'),
              onPanDown: (d) {
                final p = d.localPosition;
                if (editing) {
                  handle = points.indexWhere(
                    (point) => (point - p).distance < 34,
                  );
                  if (handle != null && handle! >= 0) setState(() {});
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
                if (editing) {
                  handle = null;
                } else if (restoring && start != null && end != null) {
                  final rect = Rect.fromPoints(start!, end!);
                  if (rect.width >= 4 && rect.height >= 4) {
                    final box = Box(
                      rect.left / size.width,
                      rect.top / size.height,
                      rect.right / size.width,
                      rect.bottom / size.height,
                    );
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) compareRegion(box);
                    });
                  } else {
                    error = 'Seret kotak lebih besar di sekitar tulisan.';
                  }
                } else if (page.mode == ScanMode.mixed &&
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
              onPanCancel: () => setState(() {
                handle = null;
                start = end = null;
              }),
              child: Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.none,
                children: [
                  Image.file(
                    File(activePath),
                    fit: BoxFit.fill,
                    filterQuality:
                        !editing &&
                            !comparingSource &&
                            page.binaryRaster == true
                        ? FilterQuality.none
                        : FilterQuality.medium,
                    cacheWidth: !editing && page.binaryRaster == true
                        ? null
                        : 1100,
                  ),
                  if (editing) CustomPaint(painter: _Corners(points, valid)),
                  if (editing && handle != null && handle! >= 0)
                    _loupe(points[handle!], size),
                  if (!editing && !comparingSource)
                    for (final r in page.riskRegions)
                      Positioned.fromRect(
                        rect: Rect.fromLTRB(
                          r.box.left * scale,
                          r.box.top * scale,
                          r.box.right * scale,
                          r.box.bottom * scale,
                        ),
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: Colors.amber.shade800,
                                width: 2,
                              ),
                              color: page.binaryRaster == true
                                  ? null
                                  : Colors.amber.withAlpha(45),
                            ),
                          ),
                        ),
                      ),
                  if (!editing && !comparingSource)
                    for (final b in page.locked)
                      area(
                        Rect.fromLTRB(
                          b.left * size.width,
                          b.top * size.height,
                          b.right * size.width,
                          b.bottom * size.height,
                        ),
                        false,
                        locked: true,
                      ),
                  if (!editing && restoring && start != null && end != null)
                    area(Rect.fromPoints(start!, end!), false, locked: true),
                  if (!editing &&
                      !restoring &&
                      page.mode == ScanMode.mixed) ...[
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
                  if (comparingSource)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          'Sumber asli (setelah crop)',
                          style: TextStyle(color: Colors.white, fontSize: 12),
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

  Widget area(Rect rect, bool ignored, {bool locked = false}) {
    final color = locked
        ? Colors.blue
        : ignored
        ? Colors.red
        : Colors.teal;
    return Positioned.fromRect(
      rect: rect,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: color, width: 2),
          color: locked ? Colors.transparent : color.withAlpha(65),
        ),
      ),
    );
  }

  Widget _shadowControls() => Column(
    children: [
      const Align(
        alignment: Alignment.centerLeft,
        child: Text(
          'Kurangi bayangan',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 6,
        children: [
          for (final mode in ShadowMode.values)
            ChoiceChip(
              label: Text(mode.label),
              selected: page.shadowMode == mode,
              onSelected: waiting ? null : (_) => updateAppearance(mode),
            ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final editing = page.raster == null;
    final enabled = widget.scanner.enabled;
    final showDebug = kDebugMode && page.debugLayers?.hasAny == true;
    return Scaffold(
      appBar: AppBar(
        title: Text(editing ? 'Rapikan halaman' : 'Pratinjau halaman'),
        actions: [
          if (!editing && !waiting)
            IconButton(
              tooltip: 'Perbesar',
              onPressed: openZoomPreview,
              icon: const Icon(Icons.zoom_in),
            ),
          if (showDebug)
            IconButton(
              tooltip: 'Inspeksi debug',
              onPressed: openDebugInspector,
              icon: const Icon(Icons.bug_report_outlined),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: waiting
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 12),
                            const Text('Memproses halaman…'),
                            TextButton(
                              onPressed: cancelRender,
                              child: const Text('Batal'),
                            ),
                          ],
                        ),
                      )
                    : canvas(),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .48,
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
                      if (page.cornersAmbiguous)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.amber.withAlpha(40),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.amber.shade700),
                          ),
                          child: Text(
                            page.boundaryHint ?? 'Periksa tepi kertas',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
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
                                    page.cornersAmbiguous = false;
                                    page.boundaryHint = null;
                                    page.turns = 0;
                                    page.shadowMode = defaultShadowMode;
                                  }),
                            child: const Text('Reset'),
                          ),
                        ],
                      ),
                      _shadowControls(),
                      const SizedBox(height: 6),
                      if (enabled) const Text('OCR hitam putih · 1 bit'),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed: waiting || !valid ? null : () => render(),
                        child: const Text('Terapkan & tinjau'),
                      ),
                    ] else ...[
                      if (page.workingSource != null) ...[
                        Wrap(
                          spacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            FilterChip(
                              label: const Text('Pulihkan tulisan'),
                              selected: restoring,
                              onSelected: waiting
                                  ? null
                                  : (value) => setState(() {
                                      restoring = value;
                                      comparingSource = false;
                                      error = null;
                                    }),
                            ),
                            if (page.locked.isNotEmpty)
                              TextButton.icon(
                                onPressed: waiting
                                    ? null
                                    : () => changeLock(null),
                                icon: const Icon(Icons.undo),
                                label: const Text('Urungkan'),
                              ),
                          ],
                        ),
                        if (restoring)
                          const Text(
                            'Seret kotak di sekitar tulisan yang ingin dipulihkan.',
                          )
                        else if (page.locked.isNotEmpty)
                          Text('${page.locked.length} area asli terkunci'),
                      ],
                      if (page.fallbackApplied)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            enabled
                                ? 'Goresan tipis dipulihkan dari sumber dalam hitam putih.'
                                : 'Sebagian bayangan dipertahankan agar tulisan tetap terbaca.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      if (page.hasRisk)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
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
                                    onPressed: openZoomPreview,
                                    icon: const Icon(Icons.zoom_in),
                                    label: const Text('Perbesar'),
                                  ),
                                  TextButton.icon(
                                    onPressed: () => Navigator.pop(
                                      context,
                                      const ScanEditorOutcome(retake: true),
                                    ),
                                    icon: const Icon(
                                      Icons.photo_camera_outlined,
                                    ),
                                    label: const Text('Foto ulang'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      _shadowControls(),
                      const SizedBox(height: 4),
                      if (enabled) const Text('OCR hitam putih · 1 bit'),
                      if (page.workingSource != null)
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          children: [
                            FilterChip(
                              label: const Text('Lihat sumber'),
                              selected: comparingSource,
                              onSelected: waiting
                                  ? null
                                  : (v) => setState(() => comparingSource = v),
                            ),
                            TextButton(
                              onPressed: waiting ? null : restoreSource,
                              child: const Text('Pulihkan sumber'),
                            ),
                          ],
                        ),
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
                      if (enabled &&
                          !restoring &&
                          page.mode == ScanMode.mixed) ...[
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
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 12,
                        children: [
                          OutlinedButton(
                            onPressed: waiting ? null : recrop,
                            child: const Text('Atur lagi'),
                          ),
                          FilledButton(
                            onPressed:
                                waiting ||
                                    (page.binaryRaster != null &&
                                        page.binaryRaster != enabled) ||
                                    (enabled &&
                                        page.mode == ScanMode.mixed &&
                                        page.hands.isEmpty)
                                ? null
                                : () {
                                    page.cornersAmbiguous = false;
                                    page.revision =
                                        widget.original.revision + 1;
                                    Navigator.pop(
                                      context,
                                      ScanEditorOutcome(page: page),
                                    );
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
