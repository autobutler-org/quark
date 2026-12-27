// cspell:ignore nodump chflags

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/cloud_only_file.dart';

/// Telling a file that is only in iCloud from one on the disk (#5683).
void main() {
  late File file;
  setUp(
    () => file = File(
      '${Directory.systemTemp.createTempSync('cloud_only').path}/é.txt',
    )..writeAsStringSync('x'),
  );
  tearDown(() => file.parent.deleteSync(recursive: true));

  test('a file on the disk is not only in the cloud', () {
    expect(isCloudOnlyFile(file.path), isFalse);
    expect(isCloudOnlyFile('${file.path}.gone'), isFalse);
  });

  // Only macOS itself can set the flag of a file in the cloud. Another one
  // shows that the flags are read from the right place.
  test('reads the flags of a file', () {
    expect(fileFlags(file.path), 0);
    Process.runSync('chflags', ['nodump,hidden', file.path]);
    expect(fileFlags(file.path), 0x8001);
    expect(fileFlags('${file.path}.gone'), 0);
  }, testOn: 'mac-os');
}
