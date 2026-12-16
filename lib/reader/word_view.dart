import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../core/theme/app_colors.dart';
import 'adapters.dart';

class WordView extends StatelessWidget {
  const WordView(this.reader, this.size, this.ink, {super.key});
  final DocxReader reader;
  final double size;
  final Color ink;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (ctx, constraints) {
      reader.viewport = constraints.maxHeight;
      return ScrollablePositionedList.builder(
        itemCount: reader.data.blocks.length,
        itemScrollController: reader.scroll,
        scrollOffsetController: reader.offset,
        itemPositionsListener: reader.positions,
        initialScrollIndex: reader.currentLocation.index,
        padding: EdgeInsets.only(bottom: constraints.maxHeight * .94),
        itemBuilder: (context, i) => Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 760),
            padding: EdgeInsets.fromLTRB(20, i == 0 ? 16 : 0, 20, 12),
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (i == 0)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 14),
                    child: Chip(
                      avatar: Icon(
                        Icons.description,
                        color: wordBlue,
                        size: 18,
                      ),
                      label: Text(
                        'DOCX',
                        style: TextStyle(
                          color: Colors.black87,
                          fontFamily: 'Inter',
                          fontSize: 12,
                        ),
                      ),
                      backgroundColor: Color(0xffe9eef2),
                      side: BorderSide.none,
                    ),
                  ),
                block(context, i),
              ],
            ),
          ),
        ),
      );
    },
  );
  Widget block(BuildContext context, int i) {
    final b = reader.data.blocks[i];
    final h = b['heading'] ?? 0;
    final colors = Theme.of(context).extension<BacaColors>()!;
    final base = TextStyle(
      fontFamily: 'Source Serif 4',
      fontFamilyFallback: const ['serif'],
      fontSize:
          size *
          (h == 1
              ? 28
              : h == 2
              ? 21
              : 18) /
          18,
      height: h == 1
          ? 36 / 28
          : h == 2
          ? 28 / 21
          : 29 / 18,
      fontWeight: h > 0 ? FontWeight.bold : FontWeight.normal,
      color: ink,
    );
    int cursor = 0;
    final matches = reader.byBlock[i] ?? [];
    List<InlineSpan> highlight(String text, TextStyle style) {
      final spans = <InlineSpan>[];
      final stop = cursor + text.length;
      int start = cursor;
      for (final hit in matches) {
        if (hit.end <= cursor) continue;
        if (hit.start >= stop) break;
        final left = hit.start.clamp(cursor, stop);
        final right = hit.end.clamp(cursor, stop);
        if (left > start)
          spans.add(
            TextSpan(
              text: text.substring(start - cursor, left - cursor),
              style: style,
            ),
          );
        final active = reader.hits[reader.active] == hit;
        spans.add(
          TextSpan(
            text: text.substring(left - cursor, right - cursor),
            style: style.copyWith(
              backgroundColor: active ? colors.active : colors.match,
              color: const Color(0xff201b10),
              decoration: active
                  ? TextDecoration.underline
                  : TextDecoration.none,
            ),
          ),
        );
        start = right;
      }
      if (start < stop)
        spans.add(TextSpan(text: text.substring(start - cursor), style: style));
      cursor = stop;
      return spans;
    }

    Widget rich(List<InlineSpan> children) => Text.rich(
      TextSpan(style: base, children: children),
      textAlign: TextAlign.left,
    );
    if (b['rows'] != null) {
      final rows = b['rows'] as List;
      final cols = rows
          .map((r) => r.length as int)
          .reduce((a, b) => a > b ? a : b);
      final cells = <TableRow>[];
      for (final row in rows) {
        final widgets = <Widget>[];
        for (final value in row) {
          widgets.add(
            Padding(
              padding: const EdgeInsets.all(8),
              child: rich(highlight(value, base)),
            ),
          );
          cursor++;
        }
        while (widgets.length < cols) {
          widgets.add(const SizedBox.shrink());
        }
        cells.add(TableRow(children: widgets));
      }
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: FixedColumnWidth(size * 9),
          border: TableBorder.all(color: ink.withValues(alpha: .4)),
          children: cells,
        ),
      );
    }
    final spans = <InlineSpan>[];
    for (final run in b['spans']) {
      if (run['image'] != null) {
        cursor++;
        spans.add(
          WidgetSpan(
            child: Image.memory(
              run['image'] as Uint8List,
              fit: BoxFit.contain,
              semanticLabel: 'Gambar dokumen',
              errorBuilder: (_, _, _) =>
                  Text('Gambar tidak tersedia', style: base),
            ),
          ),
        );
      } else {
        spans.addAll(
          highlight(
            run['text'],
            base.copyWith(
              fontWeight: run['bold'] == true
                  ? FontWeight.bold
                  : base.fontWeight,
              fontStyle: run['italic'] == true
                  ? FontStyle.italic
                  : FontStyle.normal,
            ),
          ),
        );
      }
    }
    return Semantics(header: h > 0, child: rich(spans));
  }
}
