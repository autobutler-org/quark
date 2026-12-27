import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/upload_chunk_source_io.dart';

void main() {
  test('readFileBytes reads a range, or the whole file', () async {
    final folder = Directory.systemTemp.createTempSync('chunk');
    addTearDown(() => folder.deleteSync(recursive: true));
    // More than one block long.
    final bytes = Uint8List.fromList([
      for (var i = 0; i < 600 * 1024 + 7; i++) i % 251,
    ]);
    final path = '${folder.path}/file';
    File(path).writeAsBytesSync(bytes);

    Future<List<int>> read({int start = 0, int? end}) async => [
      for (final block in await readFileBytes(
        path,
        start: start,
        end: end,
      ).toList())
        ...block,
    ];
    expect(await read(), bytes);
    expect(await read(start: 5, end: 400000), bytes.sublist(5, 400000));
    expect(await read(start: 600000, end: 9000000), bytes.sublist(600000));
    expect(await read(start: 5, end: 5), isEmpty);
  });
}
