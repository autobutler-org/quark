import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/windows_files_io.dart';

/// What the attributes of a file on Windows mean for a backup (#5684).
void main() {
  WindowsEntry entry(int attributes, [int reparseTag = 0]) =>
      WindowsEntry(name: 'a', attributes: attributes, reparseTag: reparseTag);

  test('a file is only in the cloud when reading it would fetch it', () {
    // OFFLINE, RECALL_ON_OPEN and RECALL_ON_DATA_ACCESS.
    for (final flag in [0x1000, 0x40000, 0x400000]) {
      expect(entry(0x20 | flag).isCloudOnly, isTrue, reason: '$flag');
    }
    // PINNED: always kept on this device.
    expect(entry(0x20 | 0x80000).isCloudOnly, isFalse);
  });

  test('a file OneDrive keeps on the computer is no link', () {
    const oneDrive = 0x9000601a;
    expect(entry(0x420, oneDrive).type, FileSystemEntityType.file);
    expect(entry(0x410, oneDrive).type, FileSystemEntityType.directory);
    // A symbolic link and a junction.
    expect(entry(0x420, 0xa000000c).type, FileSystemEntityType.link);
    expect(entry(0x410, 0xa0000003).type, FileSystemEntityType.link);
  });

  test('hidden is an attribute', () {
    expect(entry(0x22).isHidden, isTrue);
    expect(entry(0x20).isHidden, isFalse);
  });
}
