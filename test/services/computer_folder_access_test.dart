import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/services/computer_backup_files_macos.dart';
import 'package:quark/services/computer_folder_access.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Mac's folders behind the sandbox (#5683): what is asked of the system,
/// and what is kept for the next start.
void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory home;
  late Directory docs;
  late List<MethodCall> calls;
  Object? Function(MethodCall call)? answer;

  /// Shuts [folder], as the sandbox does after a restart, or opens it.
  void setOpen(Directory folder, bool isOpen) =>
      Process.runSync('chmod', [isOpen ? '700' : '000', folder.path]);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    home = Directory(
      Directory.systemTemp
          .createTempSync('folder_access')
          .resolveSymbolicLinksSync(),
    );
    docs = Directory('${home.path}/Documents')..createSync();
    File('${docs.path}/a.txt').writeAsStringSync('a');
    calls = [];
    answer = null;
    messenger.setMockMethodCallHandler(macComputerChannel, (call) async {
      calls.add(call);
      return switch (answer) {
        final answer? => answer(call),
        null =>
          call.method == 'bookmarkFolder' ? Uint8List.fromList([1, 2]) : null,
      };
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(macComputerChannel, null);
    setOpen(docs, true);
    home.deleteSync(recursive: true);
  });

  /// Whether this user is kept out of a folder without permission.
  bool canShut() {
    setOpen(docs, false);
    try {
      docs.listSync();
      markTestSkipped('this user can read every folder');
      return false;
    } on FileSystemException {
      return true;
    }
  }

  MacComputerBackupFiles files() =>
      MacComputerBackupFiles(home: home.path, mounts: () async => '');

  test('the home folder is the person\'s, not the sandbox\'s', () async {
    expect(
      MacComputerBackupFiles.realHome(
        '/Users/ada/Library/Containers/org.autobutler.quark/Data',
      ),
      '/Users/ada',
    );
    expect(MacComputerBackupFiles.realHome('/Users/ada'), '/Users/ada');
    expect(await files().shortcuts(), {
      ComputerFolderShortcut.downloads: '${home.path}/Downloads',
      ComputerFolderShortcut.documents: docs.path,
    });
  });

  test('a folder is opened again after a restart, before it is read', () async {
    final answered = await files().checkFolder(docs.path, added: const []);
    expect(answered.path, docs.path);
    expect(calls.single.method, 'bookmarkFolder');
    expect(calls.single.arguments, docs.path);
    calls.clear();

    // Still open from being chosen.
    await files().scan([docs.path]);
    expect(calls, isEmpty);

    if (!canShut()) return;
    answer = (call) {
      setOpen(docs, true);
      return Uint8List.fromList([3]);
    };
    final scan = await files().scan([docs.path]);
    expect(calls.single.method, 'openFolder');
    expect(calls.single.arguments, {
      'path': docs.path,
      'bookmark': [1, 2],
    });
    expect(scan.folders.single.state, ComputerFolderState.read);
    expect(scan.files.single.relativePath, 'a.txt');

    // The one macOS renewed is used from then on.
    setOpen(docs, false);
    calls.clear();
    await files().scan([docs.path]);
    expect((calls.single.arguments as Map)['bookmark'], [3]);
  });

  test('one that stays shut is not taken for missing', () async {
    await files().checkFolder(docs.path, added: const []);
    if (!canShut()) return;
    answer = (_) => throw PlatformException(code: 'openFolder');
    var scan = await files().scan([docs.path]);
    expect(scan.folders.single.state, ComputerFolderState.unreadable);
    expect(scan.folders.single.provesGone('a.txt'), isFalse);

    scan = await files().scan(['${home.path}/Gone']);
    expect(scan.folders.single.state, ComputerFolderState.missing);
  });

  test('a refused folder is not remembered', () async {
    final library = Directory('${home.path}/Library/Preferences')
      ..createSync(recursive: true);
    for (final path in [home.path, library.path]) {
      final answered = await files().checkFolder(path, added: const []);
      expect(answered.path, isNull);
    }
    expect(calls, isEmpty);
  });

  test('a folder macOS will not remember is not added', () async {
    answer = (_) => throw PlatformException(code: 'bookmarkFolder');
    await expectLater(
      files().checkFolder(docs.path, added: const []),
      throwsA(isA<PlatformException>()),
    );
  });

  test('a system that does not say has no network drives', () async {
    answer = (_) => throw PlatformException(code: 'mounts');
    expect(await const ComputerFolderAccess().mounts(), '');
  });
}
