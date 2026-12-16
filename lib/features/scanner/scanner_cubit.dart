import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../core/models.dart';
import '../../library/repository.dart';
import 'scan_page.dart';
import 'pdf_export_service.dart';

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
        )..preview = p['preview'],
    ];
  }
}

class PageProcessor {
  Future<void> render(ScanPage page, Quality quality) async {
    if (page.raster != null) return;
    final version = page.revision;
    final result = (await scannerChannel.invokeMapMethod('process', {
      'source': page.source,
      'corners': page.corners,
      'turns': page.turns,
      'filter': page.filter,
      'edge': quality.edge,
      'jpeg': quality.jpeg,
    }))!;
    if (page.revision != version) return;
    final w = page.w, h = page.h;
    page.raster = result['path'];
    page.w = result['w'];
    page.h = result['h'];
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
    Map<String, dynamic> arguments(String action) => {
      'path': page.raster,
      'action': action,
      'areas': areas.map((b) => b.values).toList(),
      'ignore': page.ignored.map((b) => b.values).toList(),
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
              line: item['line'],
              block: item['block'],
            ),
          );
        }
      }
    }
    if (areas.isNotEmpty) {
      final lines = await scannerChannel.invokeListMethod(
        'recognize',
        arguments('detect'),
      );
      check();
      for (final area in areas) {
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
        } on PlatformException {
          check();
          page.parts = readingOrder(parts);
          rethrow;
        }
        check();
        final index = parts.length - boxes.length + i;
        parts[index] = Segment(boxes[i], value ?? '', hand: true);
        if (i == 0 && value != null) progress(value);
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
  }

  void move(int from, int to) {
    pages.insert(to, pages.removeAt(from));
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
    void current() {
      check();
      if (page.revision != version || !pages.contains(page)) throw Cancelled();
    }

    final label = 'Halaman ${pages.indexOf(page) + 1} dari ${pages.length}';
    busy = label;
    notify();
    await processor.render(page, quality);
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
      page.parts = result;
      page.status = page.text.isEmpty ? Recognition.empty : Recognition.ready;
    } on PlatformException {
      current();
      page.status = Recognition.failed;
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
      if (enabled && pages.any((p) => p.text.isNotEmpty)) {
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
        if (pdf.pages.length != pages.length)
          throw const Problem('Jumlah halaman hasil ekspor salah.');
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
