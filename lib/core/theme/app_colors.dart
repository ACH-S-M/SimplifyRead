import 'package:material_ui/material_ui.dart';

const teal = Color(0xff155e75);
const ink = Color(0xff10182c);
const mint = Color(0xffc5f5e6);
const star = Color(0xfffbbf24);
const pdfRed = Color(0xffc62828);
const wordBlue = Color(0xff1559bc);

class BacaColors extends ThemeExtension<BacaColors> {
  const BacaColors();
  Color get start => const Color(0xff064a54);
  Color get end => const Color(0xff006b69);
  Color get fill => const Color(0xff68f5bb);
  Color get track => const Color(0xff387675);
  Color get match => const Color(0xfffff2b3);
  Color get active => const Color(0xffffd166);
  @override
  BacaColors copyWith() => this;
  @override
  BacaColors lerp(covariant BacaColors? other, double t) => this;
}

ColorScheme palette(bool dark) {
  final base = dark ? const ColorScheme.dark() : const ColorScheme.light();
  Color pick(int light, int night) => Color(dark ? night : light);
  return base.copyWith(
    primary: pick(0xff155e75, 0xff83d5e9),
    onPrimary: pick(0xffffffff, 0xff003641),
    primaryContainer: pick(0xffc5f5e6, 0xff134e48),
    onPrimaryContainer: pick(0xff073e39, 0xffc5f5e6),
    secondary: pick(0xff006b65, 0xff77dfcb),
    onSecondary: pick(0xffffffff, 0xff003731),
    surface: pick(0xffffffff, 0xff151d25),
    surfaceContainer: pick(0xffe9eef2, 0xff24313b),
    onSurface: pick(0xff10182c, 0xfff1f5f9),
    onSurfaceVariant: pick(0xff475569, 0xffbbc9d5),
    outline: pick(0xff697989, 0xff899ba9),
    outlineVariant: pick(0xffdde4ea, 0xff34434e),
    error: pick(0xffb42318, 0xffffb4ab),
    onError: pick(0xffffffff, 0xff690005),
  );
}
