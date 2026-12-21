import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';

FileNode _node(String path, {bool isDir = true}) => FileNode(
  name: path.split('/').last,
  size: 0,
  isDir: isDir,
  deviceName: '',
  devicePath: '',
  deviceSerial: 'SN1',
  dirPath: path,
);

/// Files offers "Restore to this phone" on a phone backup folder and on any
/// folder inside one, and nowhere else (#4167).
void main() {
  group('PhoneBackupConfig.isBackupFolder', () {
    for (final (path, want) in [
      ('users/ann/Phone backup', true),
      ('users/ann/Phone backup/Pixel 8/2024', true),
      ('/users/ann/Phone backup/', true),
      ('users/ann', false),
      ('users/ann/Photos/Phone backup', false),
      ('groups/fam/Phone backup', false),
      ('groups/fam/Shared library', false),
      ('groups/fam/Shared library/2026/08', false),
      ('groups/fam/Shared library/Phone backup', true),
      ('groups/fam/Shared library/Phone backup/Pixel 8/2026', true),
      ('Phone backup', false),
    ]) {
      test('$path is ${want ? '' : 'not '}one', () {
        expect(PhoneBackupConfig.isBackupFolder(path), want);
      });
    }
  });

  Future<List<String>> labelsFor(
    WidgetTester tester,
    FileNode item, {
    bool inArchive = false,
  }) async {
    late List<String> labels;
    final dispatched = <FileMenuAction>[];
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          final entries = FileMenu(
            item: item,
            menuActions: FileBrowserView.defaultMenuActions,
            extractingPaths: const {},
            inArchive: inArchive,
            isSearchMode: false,
            onDispatchMenuAction: (_, _, action) => dispatched.add(action),
          ).entries(context);
          labels = [for (final e in entries) e.label];
          for (final e in entries) {
            if (e.key == const ValueKey('file_menu_restoreToPhone')) {
              e.onSelected!();
            }
          }
          return const SizedBox();
        },
      ),
    );
    if (labels.contains('Restore to this phone')) {
      expect(dispatched, [FileMenuAction.restoreToPhone]);
    }
    return labels;
  }

  testWidgets('a phone backup folder offers it', (tester) async {
    expect(
      await labelsFor(tester, _node('users/ann/Phone backup/Pixel/2024')),
      contains('Restore to this phone'),
    );
  });

  for (final (why, item, inArchive) in [
    ('a file', _node('users/ann/Phone backup/a.jpg', isDir: false), false),
    ('another folder', _node('users/ann/Photos'), false),
    ('a folder inside an archive', _node('users/ann/Phone backup/x'), true),
  ]) {
    testWidgets('is not offered on $why', (tester) async {
      expect(
        await labelsFor(tester, item, inArchive: inArchive),
        isNot(contains('Restore to this phone')),
      );
    });
  }
}
