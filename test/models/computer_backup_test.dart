import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/computer_backup.dart';

/// The settings of a computer's backup as they are stored (#5574).
void main() {
  test('settings survive being stored', () {
    const settings = ComputerBackupSettings(
      enabled: true,
      serial: 'USB1',
      computerName: 'Den',
      folders: [
        ComputerBackupFolder(path: '/docs', name: 'docs', confirmed: true),
      ],
      folderNames: {'/docs': 'docs', '/old': 'docs_(1)'},
      claimed: 'USB1|users/ada/Computer backup/Den',
      leftOutOfPhotos: {'USB1'},
    );
    final read = ComputerBackupSettings.fromJson(
      jsonDecode(jsonEncode(settings.toJson())) as Map<String, dynamic>,
    );

    expect(read.toJson(), settings.toJson());
  });

  test('a file is gone only when nothing on the way was left unread', () {
    const scan = ComputerFolderScan(
      path: '/docs',
      state: ComputerFolderState.read,
      unreadable: {'private', 'taxes/cloud.pdf'},
    );
    for (final path in ['private', 'private/a/b.txt', 'taxes/cloud.pdf']) {
      expect(scan.provesGone(path), isFalse, reason: path);
    }
    for (final path in ['private.txt', 'taxes/a.pdf', 'a/private']) {
      expect(scan.provesGone(path), isTrue, reason: path);
    }
  });

  test('a backup is off when nothing, or nonsense, is stored', () {
    for (final json in [
      <String, dynamic>{},
      <String, dynamic>{'enabled': 'yes', 'folders': 3, 'serial': 1},
      <String, dynamic>{
        'folders': [
          {'path': ''},
          7,
        ],
      },
    ]) {
      final settings = ComputerBackupSettings.fromJson(json);
      expect(settings.enabled, isFalse);
      expect(settings.serial, isNull);
      expect(settings.folders, isEmpty);
    }
  });
}
