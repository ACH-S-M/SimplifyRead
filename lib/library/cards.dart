import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/models.dart';
import '../core/theme/app_colors.dart';
import '../core/theme/app_typography.dart';

String relative(int ms) {
  final delta = DateTime.now().difference(
    DateTime.fromMillisecondsSinceEpoch(ms),
  );
  if (delta.inMinutes < 1) return 'Baru saja';
  if (delta.inHours < 1) return '${delta.inMinutes} menit lalu';
  if (delta.inDays < 1) return '${delta.inHours} jam lalu';
  return '${delta.inDays} hari lalu';
}

class FileIcon extends StatelessWidget {
  const FileIcon(this.pdf, {super.key});
  final bool pdf;
  @override
  Widget build(BuildContext context) => Semantics(
    label: pdf ? 'PDF' : 'Word',
    child: Stack(
      alignment: Alignment.center,
      children: [
        Icon(
          Icons.insert_drive_file_rounded,
          size: 42,
          color: pdf ? pdfRed : wordBlue,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            pdf ? 'PDF' : 'W',
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: pdf ? 10 : 14,
              color: Colors.white,
            ),
          ),
        ),
      ],
    ),
  );
}

class Cover extends StatelessWidget {
  const Cover(this.b, {super.key});
  final Book b;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    Widget fallback() => ColoredBox(
      color: c.surfaceContainer,
      child: LayoutBuilder(
        builder: (context, box) => Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FileIcon(b.pdf),
            if (box.maxHeight > 115)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    b.title,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle.copyWith(color: c.onSurface),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: b.pdf
          ? PdfDocumentViewBuilder.file(
              b.path,
              useProgressiveLoading: true,
              builder: (_, doc) => doc == null
                  ? fallback()
                  : ColoredBox(
                      color: Colors.white,
                      child: PdfPageView(
                        document: doc,
                        pageNumber: 1,
                        maximumDpi: 60,
                      ),
                    ),
              errorBuilder: (_, _, _) => fallback(),
            )
          : fallback(),
    );
  }
}

class ResumeCard extends StatelessWidget {
  const ResumeCard(this.b, this.open, {super.key});
  final Book b;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).extension<BacaColors>()!;
    return Semantics(
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: open,
          borderRadius: BorderRadius.circular(16),
          child: Ink(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: LinearGradient(colors: [c.start, c.end]),
            ),
            child: Row(
              children: [
                SizedBox(width: 72, height: 96, child: Cover(b)),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 18,
                          height: 24 / 18,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        b.location.label,
                        style: meta.copyWith(color: Colors.white),
                      ),
                      const SizedBox(height: 14),
                      LinearProgressIndicator(
                        value: b.location.progress,
                        minHeight: 6,
                        color: c.fill,
                        backgroundColor: c.track,
                        borderRadius: BorderRadius.circular(6),
                        semanticsLabel: 'Progres membaca',
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.arrow_forward_rounded, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class FavoriteCard extends StatelessWidget {
  const FavoriteCard(this.b, this.open, this.menu, this.starred, {super.key});
  final Book b;
  final VoidCallback open, menu, starred;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: open,
        onLongPress: menu,
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AspectRatio(aspectRatio: .75, child: Cover(b)),
                  const SizedBox(height: 10),
                  Text(
                    b.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                  Text(bytesLabel(b.size), style: meta),
                ],
              ),
            ),
            Positioned(
              right: 0,
              top: 0,
              child: IconButton(
                tooltip: 'Lepas favorit',
                onPressed: starred,
                icon: const CircleAvatar(
                  backgroundColor: Colors.white,
                  radius: 16,
                  child: Icon(Icons.star_rounded, color: star, size: 28),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
