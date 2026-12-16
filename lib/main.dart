import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'core/theme/app_theme.dart';
import 'core/theme/app_typography.dart';
import 'library/library_cubit.dart';
import 'library/library_page.dart';
import 'library/local_repository.dart';
import 'library/repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await loadFonts();
  runApp(Baca(LocalRepository()));
}

class Baca extends StatelessWidget {
  const Baca(this.repository, {super.key});
  final Repository repository;
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => LibraryCubit(repository)..start(),
    child: BlocBuilder<LibraryCubit, Shelf>(
      buildWhen: (a, b) => a.theme != b.theme,
      builder: (context, s) => MaterialApp(
        title: 'Baca',
        debugShowCheckedModeBanner: false,
        locale: const Locale('id'),
        supportedLocales: const [Locale('id')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, child) => MaterialUiCompatibilityBridge(child: child!),
        theme: bacaTheme(false),
        darkTheme: bacaTheme(true),
        themeMode: switch (s.theme) {
          'Gelap' => ThemeMode.dark,
          'Terang' => ThemeMode.light,
          _ => ThemeMode.system,
        },
        home: BlocListener<LibraryCubit, Shelf>(
          listenWhen: (_, state) => state.failed && state.books != null,
          listener: (context, _) => ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Pengaturan belum tersimpan. Periksa ruang penyimpanan.',
              ),
            ),
          ),
          child: const LibraryPage(),
        ),
      ),
    ),
  );
}
