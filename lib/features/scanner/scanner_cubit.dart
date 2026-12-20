import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show FlutterError, kDebugMode;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../core/models.dart';
import '../../library/repository.dart';
import 'pdf_export_service.dart';
import 'scan_page.dart';

const scannerChannel = MethodChannel('baca/scanner');

class ImageSourceService {
  Future<List<ScanPage>> pick(String source, bool multiple) async {
    final data = await scannerChannel.invokeListMethod(source, multiple);
    return [
      for (final p in data ?? [])
        ScanPage(
            p['source'],
            p['width'],
            p['height'],
            List<double>.from(p['corners']),
          )
          ..preview = p['preview']
          ..cornersAmbiguous = p['ambiguous'] == true
          ..boundaryHint = (p['boundaryHint'] as String?)?.isNotEmpty == true
              ? p['boundaryHint'] as String
              : null
          ..debugLayers =
              kDebugMode && (p['debugPolygon'] as String?)?.isNotEmpty == true
              ? DebugLayers(polygon: p['debugPolygon'] as String)
              : null,
    ];
  }
}

class PageProcessor {
  static const int previewMaxEdge = 1280;

  Future<void> render(
    ScanPage page,
    Quality quality, {
    bool binary = true,
    bool force = false,
    bool reuseWorking = false,
    bool deletePrevious = true,
    int? targetEdge,
  }) async {
    final desiredEdge = targetEdge ?? quality.edge;
    if (!force &&
        page.raster != null &&
        (page.binaryRaster == null || page.binaryRaster == binary) &&
        (page.renderedEdge == 0 || page.renderedEdge >= desiredEdge)) {
      return;
    }
    final version = page.revision;
    final pageId = page.id;
    final canReuseWorking =
        reuseWorking &&
        page.workingSource != null &&
        (page.renderedEdge == 0 || page.renderedEdge >= desiredEdge);
    final result = (await scannerChannel.invokeMapMethod('process', {
      'source': page.source,
      'workingSource': canReuseWorking ? page.workingSource : null,
      'reuseWorking': canReuseWorking,
      'corners': page.corners,
      'turns': page.turns,
      'binary': binary,
      'shadowMode': page.shadowMode.code,
      'locked': page.lockValues,
      'previewOnly': targetEdge != null && desiredEdge < quality.edge,
      'oldRgb': deletePrevious ? page.rgb : null,
      'edge': desiredEdge,
      'jpeg': quality.jpeg,
      'oldRaster': deletePrevious ? page.raster : null,
      'oldWorking': deletePrevious && !canReuseWorking
          ? page.workingSource
          : null,
      'pageId': pageId,
      'revision': version,
    }))!;
    // PRD §4.C & A08: Abaikan keluaran proses lama berdasarkan ID dan revisi halaman.
    if (page.revision != version || page.id != pageId) return;
    final returnedId = result['pageId'] as String?;
    final returnedRev = result['revision'] as int?;
    if (returnedId != null && returnedId.isNotEmpty && returnedId != pageId) {
      return;
    }
    if (returnedRev != null && returnedRev != version) return;

    final w = page.w, h = page.h;
    page.raster = result['path'];
    page.binaryRaster = result['binary'] as bool? ?? binary;
    final rgb = result['rgb'] as String?;
    page.rgb = rgb == null || rgb.isEmpty ? null : rgb;
    page.workingSource =
        (result['workingSource'] as String?)?.isNotEmpty == true
        ? result['workingSource'] as String
        : page.raster;
    page.w = result['w'];
    page.h = result['h'];
    page.renderedEdge = desiredEdge;
    page.appliedShadowMode = ShadowMode.fromCode(
      (result['appliedShadowMode'] as int?) ?? page.shadowMode.code,
    );
    page.fallbackApplied = result['fallbackApplied'] == true;
    final rawRisks = result['riskRegions'] as List?;
    page.riskRegions = [
      for (final item in rawRisks ?? const [])
        if (item is Map) RiskRegion.fromMap(item),
    ];
    if (kDebugMode) {
      final bg = result['debugBackground'] as String?;
      final sh = result['debugShadowMap'] as String?;
      final ocr = result['debugOcrInput'] as String?;
      if ((bg?.isNotEmpty ?? false) ||
          (sh?.isNotEmpty ?? false) ||
          (ocr?.isNotEmpty ?? false)) {
        final existing = page.debugLayers ?? DebugLayers();
        if (bg?.isNotEmpty ?? false) existing.background = bg;
        if (sh?.isNotEmpty ?? false) existing.shadowMap = sh;
        if (ocr?.isNotEmpty ?? false) existing.ocrInput = ocr;
        page.debugLayers = existing;
      }
    } else {
      page.debugLayers = null;
    }

    if (w != 0 && (page.w != w || page.h != h)) {
      for (final list in [page.hands, page.ignored]) {
        for (int i = 0; i < list.length; i++) {
          final b = list[i];
          list[i] = Box(
            b.left * page.w / w,
            b.top * page.h / h,
            b.right * page.w / w,
            b.bottom * page.h / h,
          );
        }
      }
    }
  }
}

class OcrService {
  Future<List<Segment>> recognize(
    ScanPage page,
    void Function(String) progress,
    void Function() check,
  ) async {
    final areas = page.mode == ScanMode.hand
        ? [Box(0, 0, page.w.toDouble(), page.h.toDouble())]
        : page.hands;
    final bands = page.recognitionBands;
    final lineAreas = bands.isEmpty
        ? areas
        : [
            for (final a in areas)
              for (final band in bands)
                if (a.overlaps(band))
                  Box(
                    a.left,
                    a.top > band.top ? a.top : band.top,
                    a.right,
                    a.bottom < band.bottom ? a.bottom : band.bottom,
                  ),
          ];
    Map<String, dynamic> arguments(String action) => {
      'path': page.raster,
      'workingSource': page.workingSource ?? page.raster,
      'action': action,
      'shadowMode': page.shadowMode.code,
      'locked': page.lockValues,
      'binary': true,
      'bands': bands.map((b) => b.values).toList(),
      'areas': (action == 'detect' ? lineAreas : areas)
          .map((b) => b.values)
          .toList(),
      'ignore': page.ignored.map((b) => b.values).toList(),
      'riskRegions': page.riskRegions.map((r) => r.toMap()).toList(),
      'pageId': page.id,
      'revision': page.revision,
    };
    final parts = <Segment>[];
    if (page.mode != ScanMode.hand) {
      final words = await scannerChannel.invokeListMethod(
        'recognize',
        arguments('print'),
      );
      check();
      for (final item in words!) {
        final box = Box.from(item['box']);
        if (![...areas, ...page.ignored].any(box.overlaps)) {
          parts.add(
            Segment(
              box,
              item['text'],
              line: item['line'] ?? 0,
              block: item['block'] ?? 0,
              needsReview: item['needsReview'] == true,
              note: item['note'] as String?,
              alternative: item['alternative'] as String?,
            ),
          );
        }
      }
    }
    if (lineAreas.isNotEmpty) {
      final lines = await scannerChannel.invokeListMethod(
        'recognize',
        arguments('detect'),
      );
      check();
      for (final area in lineAreas) {
        if (!lines!.any((line) => area.overlaps(Box.from(line)))) {
          parts.add(Segment(area, '', hand: true));
        }
      }
      final boxes = lines!.map((line) => Box.from(line)).toList();
      for (final box in boxes) {
        parts.add(Segment(box, '', hand: true));
      }
      for (var i = 0; i < boxes.length; i++) {
        check();
        progress('Baris ${i + 1} dari ${boxes.length}');
        String? value;
        try {
          value = await scannerChannel.invokeMethod<String>('recognize', {
            ...arguments('line'),
            'box': boxes[i].values,
          });
        } on PlatformException catch (e) {
          if (e.code == 'cancelled') throw Cancelled();
          check();
          page.parts = page.mergeRecognized(readingOrder(parts));
          rethrow;
        }
        check();
        final index = parts.length - boxes.length + i;
        parts[index] = Segment(boxes[i], value ?? '', hand: true);
        if (i == 0 && value != null) progress(value);
      }
      // Batch reference lines after the corrected pass so the native HTR cache
      // changes source only once per page. Both passes apply the same exclusions.
      if (page.shadowMode != ShadowMode.off && page.hasRisk) {
        for (var i = 0; i < boxes.length; i++) {
          final box = boxes[i];
          if (!page.riskRegions.any((r) => r.box.overlaps(box))) continue;
          check();
          final index = parts.length - boxes.length + i;
          final value = parts[index].raw;
          try {
            final reference = await scannerChannel.invokeMethod<String>(
              'recognize',
              {
                ...arguments('line'),
                'shadowMode': ShadowMode.off.code,
                'box': box.values,
              },
            );
            check();
            if (reference != null && reference.trim() != value.trim()) {
              parts[index] = Segment(
                box,
                value,
                hand: true,
                alternative: reference.trim().isEmpty ? null : reference,
                note: 'Hasil tulisan tangan berbeda dari sumber',
              );
            }
          } on PlatformException catch (e) {
            if (e.code == 'cancelled') throw Cancelled();
            check();
            parts[index] = Segment(
              box,
              value,
              hand: true,
              note: 'Perbandingan dengan sumber gagal',
            );
          }
        }
      }
    }
    return readingOrder(parts);
  }
}

class Cancelled implements Exception {}

class ScannerCubit extends Cubit<int> {
  ScannerCubit(
    this.repo, {
    ImageSourceService? images,
    PageProcessor? processor,
    OcrService? engine,
  }) : images = images ?? ImageSourceService(),
       processor = processor ?? PageProcessor(),
       engine = engine ?? OcrService(),
       super(0);
  final Repository repo;
  final ImageSourceService images;
  final PageProcessor processor;
  final OcrService engine;
  final pages = <ScanPage>[];
  Quality quality = Quality.standard;
  bool enabled = true, a4 = true, cancelled = false, committing = false;
  String? busy;
  void notify() {
    if (!isClosed) emit(state + 1);
  }

  void check() {
    if (cancelled || isClosed) throw Cancelled();
  }

  void cancel() {
    if (committing) return;
    cancelled = true;
    busy = 'Membatalkan…';
    notify();
    scannerChannel.invokeMethod<void>('cancel').catchError((_) {});
  }

  void move(int from, int to) {
    pages.insert(to, pages.removeAt(from));
    notify();
  }

  void setShadowMode(ScanPage page, ShadowMode mode) {
    if (page.shadowMode == mode) return;
    page.shadowMode = mode;
    page.invalidate(image: true, keepWorking: page.workingSource != null);
    notify();
  }

  void qualityChanged(Quality value) {
    quality = value;
    for (final page in pages) {
      page.invalidate(image: true);
    }
    notify();
  }

  Future<void> read(ScanPage page, {bool retry = false}) async {
    final version = page.revision;
    final pageId = page.id;
    void current() {
      check();
      if (page.revision != version ||
          page.id != pageId ||
          !pages.contains(page)) {
        throw Cancelled();
      }
    }

    final label = 'Halaman ${pages.indexOf(page) + 1} dari ${pages.length}';
    busy = label;
    notify();
    try {
      await processor.render(page, quality, binary: enabled);
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') throw Cancelled();
      rethrow;
    }
    current();
    if (!enabled || (!retry && page.status != Recognition.pending)) return;
    try {
      String? example;
      final result = await engine.recognize(page, (message) {
        if (!message.startsWith('Baris ')) example ??= message;
        busy = [
          label,
          message,
          if (example != null && example != message) example,
        ].join('\n');
        notify();
      }, current);
      current();
      page.parts = page.mergeRecognized(result);
      page.status = page.text.isEmpty ? Recognition.empty : Recognition.ready;
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') throw Cancelled();
      current();
      page.status = Recognition.failed;
      if (page.parts.isEmpty) page.parts = page.mergeRecognized([]);
      if (page.mode != ScanMode.print && page.parts.isEmpty) {
        final boxes = page.hands.isEmpty
            ? [Box(0, 0, page.w.toDouble(), page.h.toDouble())]
            : page.hands;
        page.parts = [for (final b in boxes) Segment(b, '', hand: true)];
      }
    }
    notify();
  }

  Future<Book> export(String name) async {
    final path = (await scannerChannel.invokeMethod<String>('temp'))!;
    final temp = File(path);
    try {
      Uint8List? font;
      if (enabled && pages.any((p) => p.finalText.isNotEmpty)) {
        try {
          font = (await rootBundle.load('assets/fonts/Inter.ttf')).buffer
              .asUint8List();
        } on FlutterError {
          font = await File('/system/fonts/Roboto-Regular.ttf').readAsBytes();
        }
      }
      check();
      await _write(path, pages, a4, font);
      check();
      final pdf = await PdfDocument.openFile(path);
      try {
        if (pdf.pages.length != pages.length) {
          throw const Problem('Jumlah halaman hasil ekspor salah.');
        }
      } finally {
        await pdf.dispose();
      }
      final hash = (await scannerChannel.invokeMethod<String>('digest', path))!;
      check();
      committing = true;
      busy = 'Menyimpan ke koleksi…';
      notify();
      return (await repo.import((
        type: 'pdf',
        name: name,
        path: path,
        hash: hash,
      ))).book;
    } finally {
      committing = false;
      if (await temp.exists()) await temp.delete();
    }
  }

  static Future<void> _write(
    String path,
    List<ScanPage> pages,
    bool a4,
    Uint8List? font,
  ) => Isolate.run(() => const PdfExportService().write(path, pages, a4, font));

  @override
  Future<void> close() async {
    cancelled = true;
    await super.close();
    await scannerChannel.invokeMethod<void>('clean');
  }
}
