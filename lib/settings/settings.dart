import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/models.dart';
import '../core/theme/app_typography.dart';
import '../library/library_cubit.dart';

const papers = <String, (Color, Color)>{
  'Putih': (Colors.white, Color(0xff171a20)),
  'Sepia': (Color(0xfff8f1e3), Color(0xff3b3024)),
  'Gelap': (Color(0xff202428), Color(0xfff2f0ea)),
};
String paperName(BuildContext context, Shelf s) => s.paper == 'Otomatis'
    ? (Theme.of(context).brightness == Brightness.dark ? 'Gelap' : 'Putih')
    : s.paper;

void appearance(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: BlocBuilder<LibraryCubit, Shelf>(
          builder: (context, s) {
            final c = Theme.of(context).colorScheme;
            final cubit = context.read<LibraryCubit>();
            void size(double n) => cubit.prefer('size', n.round().toString());
            final active = paperName(context, s);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Tampilan bacaan', style: section),
                const SizedBox(height: 16),
                Text('Ukuran teks · ${s.size.round()} sp', style: titleStyle),
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Perkecil teks',
                      onPressed: s.size > 14 ? () => size(s.size - 1) : null,
                      icon: const Icon(Icons.remove),
                    ),
                    Expanded(
                      child: Slider(
                        value: s.size,
                        min: 14,
                        max: 28,
                        divisions: 14,
                        onChanged: size,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Perbesar teks',
                      onPressed: s.size < 28 ? () => size(s.size + 1) : null,
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final e in papers.entries)
                      Semantics(
                        selected: e.key == active,
                        button: true,
                        child: InkWell(
                          onTap: () => cubit.prefer('paper', e.key),
                          child: Container(
                            width: ((MediaQuery.sizeOf(context).width - 56) / 3)
                                .clamp(88, 150)
                                .toDouble(),
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: e.value.$1,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                width: 2,
                                color: e.key == active
                                    ? c.primary
                                    : c.outlineVariant,
                              ),
                            ),
                            child: Column(
                              children: [
                                Text(
                                  'Aa',
                                  style: TextStyle(
                                    fontFamily: 'Source Serif 4',
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                    color: e.value.$2,
                                  ),
                                ),
                                Text(
                                  '${e.key == active ? '✓ ' : ''}${e.key}',
                                  style: TextStyle(color: e.value.$2),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                TextButton(
                  onPressed: () => cubit.prefer('paper', 'Otomatis'),
                  child: Text(
                    s.paper == 'Otomatis'
                        ? '✓ Mengikuti tema aplikasi'
                        : 'Ikuti tema aplikasi',
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.s, {super.key});
  final Shelf s;
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<LibraryCubit>();
    Widget label(String t) => Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Text(t, style: section),
    );
    return ListView(
      children: [
        label('Tampilan'),
        ListTile(
          leading: const Icon(Icons.contrast_rounded),
          title: const Text('Tema aplikasi'),
          trailing: DropdownButton<String>(
            value: s.theme,
            items: [
              for (final t in ['Sistem', 'Terang', 'Gelap'])
                DropdownMenuItem(value: t, child: Text(t)),
            ],
            onChanged: (v) => cubit.prefer('theme', v!),
          ),
        ),
        label('Membaca'),
        ListTile(
          leading: const Icon(Icons.text_fields),
          title: const Text('Tampilan Word'),
          subtitle: Text('${s.size.round()} sp · ${s.paper}'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => appearance(context),
        ),
        label('Penyimpanan'),
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: const Text('Salinan lokal'),
          subtitle: Text(
            '${s.books!.length} dokumen · ${bytesLabel(s.books!.fold<int>(0, (n, b) => n + b.size))}',
          ),
        ),
        const Text(
          'Salinan disimpan di perangkat ini. Menghapus salinan tidak mengubah file asli.',
          style: meta,
        ),
      ],
    );
  }
}
