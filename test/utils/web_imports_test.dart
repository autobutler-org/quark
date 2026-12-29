import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/web_download.dart';

/// Libraries the WebAssembly build does not have. A condition on one is false in Chrome and true in Firefox, so
/// Chrome silently gets the stand-in (#5906).
final _notInWasm = RegExp(
  r'''dart\.library\.(html|js|js_util|indexed_db|svg|web_audio|web_gl)\b'''
  r'''|['"]dart:(html|js|js_util|indexed_db|svg|web_audio|web_gl)['"]''',
);

void main() {
  test('no import depends on a library the WebAssembly build lacks', () {
    final offenders = <String>[];
    for (final root in ['lib', 'packages']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        if (RegExp(r'/(build|\.dart_tool|test)/').hasMatch(file.path)) continue;
        for (final (i, line) in file.readAsLinesSync().indexed) {
          if (line.trimLeft().startsWith('//')) continue;
          if (_notInWasm.hasMatch(line)) offenders.add('${file.path}:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'use dart.library.js_interop and package:web instead',
    );
  });

  test('a browser download off the web fails rather than looking saved', () {
    // The stand-in used to answer null, which the app took for a zip the
    // browser was saving.
    final url = Uri.parse('https://quark.local/file');
    for (final save in [
      () => saveBytesForDownload(Uint8List(1), 'a.txt'),
      () => saveUrlForDownload(url, 'a.txt'),
      () => submitFormForDownload(url, const {}),
      () => holdAsBlob(const Stream.empty()),
    ]) {
      expect(save(), throwsUnsupportedError);
    }
  });
}
