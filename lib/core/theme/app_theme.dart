import 'package:material_ui/material_ui.dart';

import 'app_colors.dart';
import 'app_typography.dart';

ThemeData bacaTheme(bool dark) {
  final c = palette(dark);
  return ThemeData(
    colorScheme: c,
    useMaterial3: true,
    fontFamily: 'Inter',
    extensions: const [BacaColors()],
    scaffoldBackgroundColor: dark
        ? const Color(0xff0d141b)
        : const Color(0xfff7f8fa),
    appBarTheme: AppBarThemeData(
      backgroundColor: c.surface,
      foregroundColor: c.onSurface,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: titleStyle.copyWith(
        color: c.onSurface,
        fontFamily: 'Inter',
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 80,
      backgroundColor: c.surface,
      indicatorColor: c.primaryContainer,
      surfaceTintColor: Colors.transparent,
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(
          color: c.onSurface,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    iconButtonTheme: const IconButtonThemeData(
      style: ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.square(48))),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
  );
}
