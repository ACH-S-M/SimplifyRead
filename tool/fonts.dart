import 'dart:io';

Future<void> main() async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    for (final family in ['Inter', 'SourceSerif4']) {
      for (final suffix in ['', '-Italic', 'OFL.txt']) {
        final license = suffix == 'OFL.txt';
        final name = license ? suffix : '$family$suffix[opsz,wght].ttf';
        final file = File(
          'assets/fonts/$family${license ? '-OFL.txt' : '$suffix.ttf'}',
        );
        if (await file.exists()) continue;
        final url = Uri.https(
          'raw.githubusercontent.com',
          '/google/fonts/main/ofl/${family.toLowerCase()}/$name',
        );
        final r = await (await http.getUrl(url)).close();
        if (r.statusCode != 200)
          throw HttpException('HTTP ${r.statusCode}', uri: url);
        final temp = File('${file.path}.tmp');
        await r.pipe(temp.openWrite());
        if (await temp.length() < (license ? 1000 : 100000))
          throw const FormatException('Aset tidak lengkap');
        await temp.rename(file.path);
      }
    }
  } finally {
    http.close(force: true);
  }
}
