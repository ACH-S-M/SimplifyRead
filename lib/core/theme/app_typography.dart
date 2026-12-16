import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

const logo = TextStyle(
  fontSize: 26,
  height: 32 / 26,
  fontWeight: FontWeight.w800,
  letterSpacing: -.6,
);
const section = TextStyle(
  fontSize: 20,
  height: 1.4,
  fontWeight: FontWeight.w700,
);
const titleStyle = TextStyle(
  fontSize: 16,
  height: 22 / 16,
  fontWeight: FontWeight.w600,
);
const meta = TextStyle(fontSize: 13, height: 18 / 13);
Future<void> loadFonts() async {
  final assets = (await AssetManifest.loadFromAssetBundle(rootBundle))
      .listAssets();
  for (final name in ['Inter', 'SourceSerif4']) {
    final base = 'assets/fonts/$name';
    if (!assets.contains('$base.ttf')) continue;
    final loader = FontLoader(name == 'Inter' ? name : 'Source Serif 4');
    for (final f in ['$base.ttf', '$base-Italic.ttf']) {
      if (assets.contains(f)) loader.addFont(rootBundle.load(f));
    }
    await loader.load();
    LicenseRegistry.addLicense(() async* {
      yield LicenseEntryWithLineBreaks([
        name,
      ], await rootBundle.loadString('$base-OFL.txt'));
    });
  }
}
