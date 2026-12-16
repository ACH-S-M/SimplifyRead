import 'dart:io';
import 'dart:convert';

Future<void> main() async {
  final root = Directory('android/app/src/main/assets/trocr')
    ..createSync(recursive: true);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    for (final name in [
      'config.json',
      'preprocessor_config.json',
      'tokenizer.json',
      'onnx/encoder_model_quantized.onnx',
      'onnx/decoder_model_quantized.onnx',
    ]) {
      final target = File('${root.path}/${name.split('/').last}');
      if (target.existsSync()) continue;
      final url = Uri.parse(
        'https://huggingface.co/Xenova/trocr-small-handwritten/resolve/9ef961fec33b56615026fbe77b9da68d6237cddb/$name',
      );
      final response = await (await client.getUrl(url)).close();
      if (response.statusCode != 200)
        throw HttpException('HTTP ${response.statusCode}', uri: url);
      final tmp = File('${target.path}.tmp');
      try {
        await response.pipe(tmp.openWrite());
        if (name.endsWith('.onnx')) {
          if (tmp.lengthSync() < 20000000)
            throw const FormatException('Model tidak lengkap');
        } else {
          jsonDecode(tmp.readAsStringSync());
        }
        tmp.renameSync(target.path);
      } finally {
        if (tmp.existsSync()) tmp.deleteSync();
      }
    }
    final tokenizer = File('${root.path}/tokenizer.json');
    final vocab = jsonDecode(tokenizer.readAsStringSync())['model']['vocab'];
    final tokens = <String>[];
    if (vocab is List) {
      for (final pair in vocab) {
        tokens.add(pair[0] as String);
      }
    } else {
      tokens.addAll(List<String>.filled(vocab.length as int, ''));
      (vocab as Map).forEach(
        (key, value) => tokens[value as int] = key as String,
      );
    }
    if (tokens.length < 64000 || tokens[2] != '</s>')
      throw const FormatException('Tokenizer tidak cocok');
    File('${root.path}/tokens.json').writeAsStringSync(jsonEncode(tokens));
  } finally {
    client.close(force: true);
  }
}
