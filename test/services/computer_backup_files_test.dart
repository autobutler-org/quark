// cspell:ignore pyvenv venv fsutil

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_files_io.dart';
import 'package:quark/utils/windows_paths.dart';

bool _isCloud(String path) => path.split('/').last.startsWith('cloud');

/// Reading a real computer's folders for a backup (#5574).
void main() {
  late Directory home;
  late Directory docs;

  setUp(() async {
    final made = await Directory.systemTemp.createTemp('computer_backup_files');
    home = Directory(fromWindowsPath(made.resolveSymbolicLinksSync()));
    docs = await Directory('${home.path}/Documents').create();
  });
  tearDown(() => home.delete(recursive: true));

  LocalComputerBackupFiles files({String mounts = ''}) =>
      LocalComputerBackupFiles(home: home.path, mounts: () async => mounts);

  /// A computer where what is called `cloud` is only in iCloud.
  LocalComputerBackupFiles cloudy() => LocalComputerBackupFiles(
    home: home.path,
    mounts: () async => '',
    isCloudOnly: _isCloud,
  );

  void write(String path, [String content = 'x']) => File('${docs.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  Future<ComputerBackupScan> scan({int maxFiles = 100, String mounts = ''}) =>
      files(mounts: mounts).scan([docs.path], maxFiles: maxFiles);

  List<String> found(ComputerBackupScan scan) => [
    for (final file in scan.files) file.relativePath,
  ];

  test('lists files in every folder with their size and time', () async {
    write('b.txt', 'four');
    write('taxes/2025/form.pdf');
    final result = await scan();

    expect(found(result), ['b.txt', 'taxes/2025/form.pdf']);
    final file = result.files.first;
    expect(file.path, '${docs.path}/b.txt');
    expect(file.size, 4);
    expect(
      file.modified,
      File(file.path).lastModifiedSync().microsecondsSinceEpoch,
    );
    expect(result.folders.single.state, ComputerFolderState.read);
  });

  test('passes over what the rules say, and counts it', () async {
    write('keep.txt');
    write('.ssh/id_ed25519');
    write('.hidden');
    write('film.mkv.part');
    write('empty.txt', '');
    write('app/node_modules/x/index.js');
    write('app/venv/pyvenv.cfg');
    write('target/plan.txt');
    Link('${docs.path}/link').createSync(home.path);
    final result = await scan();

    expect(found(result), ['keep.txt', 'target/plan.txt']);
    expect(result.skips.counts, {
      ComputerBackupSkip.rebuildable: 2,
      ComputerBackupSkip.empty: 1,
      ComputerBackupSkip.link: 1,
    });
    expect(result.skips.listed(), isEmpty);
  });

  // On Windows the listing itself says so: see the Windows tests below.
  test('counts what is only in the cloud, and never opens it', () async {
    write('here.txt');
    write('cloud.pdf', 'far away');
    write('cloud folder/a.txt');
    write('.old.pdf.icloud');
    final result = await cloudy().scan([docs.path]);

    expect(found(result), ['here.txt']);
    expect(result.skips.counts, {ComputerBackupSkip.cloudOnly: 3});
    expect(result.skips.listed(), isEmpty);
    expect(result.folders.single.provesGone('cloud folder/a.txt'), isFalse);
    expect(result.folders.single.provesGone('cloud.pdf'), isFalse);
  }, testOn: '!windows');

  test('does not download a file that left after the scan', () async {
    write('cloud.pdf', 'far away');
    final path = '${docs.path}/cloud.pdf';
    await expectLater(
      cloudy().hash(path, size: 8),
      throwsA(isA<FileSystemException>()),
    );
    expect(await cloudy().open(path), isNull);
  });

  test('names a file over 4 GiB', () async {
    write('small.txt');
    // Sparse: it takes no room on the disk.
    final big = File('${docs.path}/big.iso').openSync(mode: FileMode.write)
      ..truncateSync(4 * 1024 * 1024 * 1024 + 1)
      ..closeSync();
    expect(big, isNotNull);
    final result = await scan();

    expect(found(result), ['small.txt']);
    expect(result.skips.listed().single.path, '${docs.path}/big.iso');
    expect(result.skips.listed().single.reason, ComputerBackupSkip.tooLarge);
  });

  test('says how many files are over the limit', () async {
    for (final name in ['a', 'b', 'c']) {
      write('$name.txt');
    }
    final result = await scan(maxFiles: 2);

    expect(found(result), ['a.txt', 'b.txt']);
    expect(result.folders.single.leftOut, 1);
    expect(result.folders.single.provesGone('z.txt'), isFalse);
  });

  test('a missing folder is missing, and the next one is still read', () async {
    write('a.txt');
    final result = await files().scan(['${home.path}/Gone', docs.path]);

    expect(result.folders.map((folder) => folder.state), [
      ComputerFolderState.missing,
      ComputerFolderState.read,
    ]);
    expect(found(result), ['a.txt']);
  });

  test('a folder with no permission proves nothing about its files', () async {
    write('a.txt');
    write('private/b.txt');
    Process.runSync('chmod', ['000', '${docs.path}/private']);
    addTearDown(
      () => Process.runSync('chmod', ['700', '${docs.path}/private']),
    );
    try {
      Directory('${docs.path}/private').listSync();
      return markTestSkipped('this user can read every folder');
    } on FileSystemException {
      // What the test needs.
    }
    final result = await scan();

    expect(found(result), ['a.txt']);
    expect(result.skips.listed().single.reason, ComputerBackupSkip.unreadable);
    expect(result.folders.single.provesGone('private/b.txt'), isFalse);
    expect(result.folders.single.provesGone('c.txt'), isTrue);
  }, testOn: '!windows');

  test('a network drive inside a folder is not read', () async {
    write('Quark/a.txt');
    final result = await scan(
      mounts: 'https://quark.local/dav ${docs.path}/Quark fuse rw 0 0',
    );

    expect(result.files, isEmpty);
    expect(result.skips.counts, {ComputerBackupSkip.networkDrive: 1});
  });

  test('hashes a file, small or large, and looks at it again', () async {
    write('small.txt', 'abc');
    write('large.txt', 'a' * (1024 * 1024 + 1));
    final reader = files();

    expect(
      await reader.hash('${docs.path}/small.txt', size: 3),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(
      await reader.hash('${docs.path}/large.txt', size: 1024 * 1024 + 1),
      hasLength(64),
    );
    final file = (await scan()).files.last;
    expect((await reader.look(file))!.modified, file.modified);
    File(file.path).deleteSync();
    expect(await reader.look(file), isNull);
  });

  group('a folder that can be added', () {
    Future<ComputerFolderRefusal?> check(
      String path, {
      List<String> added = const [],
      String mounts = '',
    }) async =>
        (await files(mounts: mounts).checkFolder(path, added: added)).refusal;

    test('is one of the person\'s own, by its real path', () async {
      final link = Link('${home.path}/shortcut')..createSync(docs.path);
      final answer = await files().checkFolder(link.path, added: const []);

      expect(answer.refusal, isNull);
      expect(answer.path, docs.path);
    });

    test('is not home, the system, or hidden', () async {
      Directory('${home.path}/.config/app').createSync(recursive: true);
      expect(await check(home.path), ComputerFolderRefusal.home);
      expect(await check(home.parent.path), ComputerFolderRefusal.home);
      // On Windows `/` is the drive the tests run on.
      expect(
        await check(Platform.isWindows ? r'C:\' : '/'),
        ComputerFolderRefusal.system,
      );
      expect(
        await check(Platform.isWindows ? r'C:\Windows\System32' : '/usr/share'),
        ComputerFolderRefusal.system,
      );
      expect(
        await check('${home.path}/.config/app'),
        ComputerFolderRefusal.hidden,
      );
      expect(await check('${home.path}/Gone'), ComputerFolderRefusal.missing);
    });

    test('shares nothing with one already added', () async {
      final inside = Directory('${docs.path}/taxes')..createSync();
      expect(
        await check(inside.path, added: [docs.path]),
        ComputerFolderRefusal.overlaps,
      );
      expect(
        await check(docs.path, added: [inside.path]),
        ComputerFolderRefusal.overlaps,
      );
    });

    test('is not a Quark, on this computer or over the network', () async {
      final data = Directory('${home.path}/quark/data/files')
        ..createSync(recursive: true);
      expect(await check(data.path), ComputerFolderRefusal.quarkData);
      expect(
        await check('${home.path}/quark'),
        ComputerFolderRefusal.quarkData,
      );
      expect(
        await check(
          docs.path,
          mounts: 'https://quark.local/dav ${docs.path} fuse rw 0 0',
        ),
        ComputerFolderRefusal.networkDrive,
      );
    });
  });

  group('looking at some places only', () {
    Future<ComputerBackupScan> look(Set<String> inside) =>
        files().scan([docs.path], only: {docs.path: inside});

    setUp(() {
      write('a.txt');
      write('taxes/2025/form.pdf');
      write('taxes/2025/notes.txt');
      write('photos/cat.jpg');
      write('app/package.json');
      write('app/node_modules/x/index.js');
    });

    test('finds a file, and everything in a folder', () async {
      expect(found(await look({'a.txt'})), ['a.txt']);
      expect(found(await look({'taxes'})), [
        'taxes/2025/form.pdf',
        'taxes/2025/notes.txt',
      ]);
      expect(found(await look({''})), hasLength(5));
    });

    test('counts a file once when its folder changed too', () async {
      expect(found(await look({'taxes/2025', 'taxes/2025/form.pdf'})), [
        'taxes/2025/form.pdf',
        'taxes/2025/notes.txt',
      ]);
    });

    test('finds nothing where nothing is left, and says so calmly', () async {
      final result = await look({'gone.txt', 'gone/too/a.txt'});
      expect(found(result), isEmpty);
      expect(result.folders.single.state, ComputerFolderState.read);
      expect(result.skips.counts, isEmpty);
    });

    test('keeps out of what a full scan keeps out of', () async {
      write('.ssh/id');
      Link('${docs.path}/link').createSync('${docs.path}/taxes');
      expect(
        found(
          await look({
            '.ssh/id',
            'app/node_modules/x/index.js',
            'link/2025/form.pdf',
          }),
        ),
        isEmpty,
      );
    });

    test('says when the added folder is missing', () async {
      docs.deleteSync(recursive: true);
      final result = await look({'a.txt'});
      expect(result.folders.single.state, ComputerFolderState.missing);
    });
  });

  test('tells a file that is gone from one it cannot see', () async {
    write('here.txt');
    write('gone.txt');
    write('taxes/form.pdf');
    final all = (await scan()).files;
    File('${docs.path}/gone.txt').deleteSync();
    Directory('${docs.path}/taxes').deleteSync(recursive: true);

    expect(await files().gone(all), {
      '${docs.path}/gone.txt',
      '${docs.path}/taxes/form.pdf',
    });

    docs.renameSync('${home.path}/unplugged');
    expect(await files().gone(all), isEmpty);
  });

  group('on Windows', () {
    void attribute(String flag, String path) {
      final result = Process.runSync('attrib', [
        flag,
        shownPath('${docs.path}/$path'),
      ]);
      expect('${result.stdout}${result.stderr}'.trim(), isEmpty);
    }

    test('a file over 260 characters deep is found and read', () async {
      final deep = List.filled(4, 'long name ' * 10 + 'x').join('/');
      write('$deep/a.txt', 'abc');
      final file = (await scan()).files.single;

      expect(file.path.length, greaterThan(400));
      expect(await files().hash(file.path, size: 3), startsWith('ba7816bf'));
      expect((await files().look(file))!.modified, file.modified);
      final source = await files().open(file.path);
      expect(source!.size, 3);
      source.release();
      expect(
        found(
          await files().scan(
            [docs.path],
            only: {
              docs.path: {deep},
            },
          ),
        ),
        ['$deep/a.txt'],
      );
    });

    test('a file only in OneDrive is counted, and never opened', () async {
      write('here.txt');
      write('cloud.txt', 'abc');
      final before = (await scan()).files.first;
      // OneDrive's own flags can't be set by hand, and this one means the
      // same.
      attribute('+O', 'cloud.txt');
      final result = await scan();

      expect(found(result), ['here.txt']);
      expect(result.skips.counts, {ComputerBackupSkip.cloudOnly: 1});
      expect(result.folders.single.provesGone('cloud.txt'), isFalse);
      // One that went to the cloud after the scan.
      await expectLater(
        files().hash(before.path, size: 3),
        throwsA(isA<FileSystemException>()),
      );
      expect(await files().open(before.path), isNull);
      expect(await files().look(before), isNotNull);
    });

    test('hidden files and folders are passed over', () async {
      write('here.txt');
      write('secret.txt');
      write('settings/a.txt');
      attribute('+H', 'secret.txt');
      attribute('+H', 'settings');
      final result = await scan();

      expect(found(result), ['here.txt']);
      expect(result.skips.counts, isEmpty);
      expect(
        found(
          await files().scan(
            [docs.path],
            only: {
              docs.path: {'secret.txt', 'settings/a.txt'},
            },
          ),
        ),
        isEmpty,
      );
      final answer = await files().checkFolder(
        '${docs.path}/settings',
        added: const [],
      );
      expect(answer.refusal, ComputerFolderRefusal.hidden);
    });

    test('a locked file is found but not read, until it is let go', () async {
      write('mail.pst', 'abc');
      final lock = File('${docs.path}/mail.pst').openSync(mode: FileMode.append)
        ..lockSync();
      final file = (await scan()).files.single;
      await expectLater(
        files().hash(file.path, size: 3),
        throwsA(isA<FileSystemException>()),
      );
      expect((await files().look(file))!.size, 3);
      final source = await files().open(file.path);
      await expectLater(
        source!.putRange(
          uri: Uri.parse('http://localhost'),
          headers: const {},
          start: 0,
          end: 3,
        ),
        throwsA(isA<FileSystemException>()),
      );

      lock
        ..unlockSync()
        ..closeSync();
      expect(await files().hash(file.path, size: 3), startsWith('ba7816bf'));
    });

    test('a name that changed only by case is another file', () async {
      write('Taxes/Form.pdf');
      final before = (await scan()).files.single;
      Directory('${docs.path}/Taxes').renameSync('${docs.path}/taxes');

      expect(found(await scan()), ['taxes/Form.pdf']);
      expect(await files().look(before), isNull);
      expect(await files().gone([before]), {before.path});
    });

    test('names that differ only by case are two files', () async {
      final result = Process.runSync('fsutil', [
        'file',
        'setCaseSensitiveInfo',
        shownPath(docs.path),
        'enable',
      ]);
      if (result.exitCode != 0) {
        return markTestSkipped('this Windows tells no case apart');
      }
      write('a.txt', 'abc');
      write('A.txt', 'four');
      final both = (await scan()).files;

      expect([for (final file in both) file.relativePath], ['A.txt', 'a.txt']);
      expect([for (final file in both) file.size], [4, 3]);
      expect((await files().look(both.last))!.size, 3);
      expect(await files().hash(both.last.path, size: 3), startsWith('ba7816'));
    });

    test('the top of the system drive is refused', () async {
      final answer = await files().checkFolder(r'C:\', added: const []);
      expect(answer.refusal, ComputerFolderRefusal.system);
    });
  }, skip: Platform.isWindows ? null : 'Windows only');
}
