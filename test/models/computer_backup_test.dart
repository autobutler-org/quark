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
