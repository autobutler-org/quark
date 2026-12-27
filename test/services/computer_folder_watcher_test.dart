import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/computer_folder_watcher_io.dart';
import 'package:quark/utils/windows_paths.dart';

/// Hearing about changes in a real folder (#5575).
void main() {
  late Directory docs;
  late LocalComputerFolderWatcher watcher;
  final heard = <String>{};
  var limits = 0;

  setUp(() async {
    final made = await Directory.systemTemp.createTemp('folder_watcher');
    docs = Directory(fromWindowsPath(made.resolveSymbolicLinksSync()));
    watcher = LocalComputerFolderWatcher(
      batchEvery: const Duration(milliseconds: 20),
      lookForMissingEvery: const Duration(milliseconds: 50),
    );
    heard.clear();
    limits = 0;
  });
  tearDown(() async {
    await watcher.stop();
    if (docs.existsSync()) docs.deleteSync(recursive: true);
  });

  Future<void> watch([List<String>? folders]) async {
    await watcher.watch(
      folders ?? [docs.path],
      onChanged: heard.addAll,
      onLimit: () => limits++,
    );
    if (Platform.isLinux) return;
    // Windows starts to watch a moment after it was asked, and macOS also
    // tells of what happened just before.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    heard.clear();
  }

  File write(String path, [String content = 'x']) => File('${docs.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  /// Waits until every one of [paths] was heard of.
  Future<void> hears(List<String> paths) async {
    final wanted = {for (final path in paths) '${docs.path}/$path'};
    final until = DateTime.now().add(const Duration(seconds: 10));
    while (!heard.containsAll(wanted) && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(heard, containsAll(wanted));
  }

  Future<void> hearsNothing() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(heard, isEmpty);
  }

  test('files made, changed and removed, at any depth', () async {
    write('a.txt');
    write('taxes/2025/form.pdf');
    await watch();
    write('a.txt', 'changed');
    write('taxes/2025/new.pdf');
    File('${docs.path}/taxes/2025/form.pdf').deleteSync();

    await hears(['a.txt', 'taxes/2025/new.pdf', 'taxes/2025/form.pdf']);
  }, testOn: 'linux || mac-os || windows');

  test('a folder made later, and what is put in it afterwards', () async {
    await watch();
    write('new/deep/a.txt');
    await hears(['new']);
    heard.clear();
    write('new/deep/b.txt');
    await hears(['new/deep/b.txt']);
  }, testOn: 'linux || mac-os || windows');

  test('a download once it has its real name', () async {
    await watch();
    final part = write('film.mkv.part');
    await hearsNothing();
    part.renameSync('${docs.path}/film.mkv');
    await hears(['film.mkv']);
    expect(heard, {'${docs.path}/film.mkv'});
  }, testOn: 'linux || mac-os || windows');

  test('a renamed folder under its new name only', () async {
    write('old/deep/a.txt');
    await watch();
    Directory('${docs.path}/old').renameSync('${docs.path}/new');
    await hears(['old', 'new']);
    heard.clear();
    write('new/deep/a.txt', 'changed');
    await hears(['new/deep/a.txt']);
    expect(heard.where((path) => path.contains('/old')), isEmpty);
  }, testOn: 'linux || mac-os || windows');

  test('nothing hidden or rebuildable', () async {
    write('app/package.json');
    write('app/node_modules/x/index.js');
    write('.cache/x');
    await watch();
    write('app/node_modules/x/index.js', 'changed');
    write('.cache/x', 'changed');
    write('.hidden');
    await hearsNothing();
  }, testOn: 'linux || mac-os || windows');

  test('a folder that is missing, once it is there', () async {
    await watch([docs.path, '${docs.path}/drive']);
    await watch(['${docs.path}/drive']);
    write('drive/a.txt');
    await hears(['drive']);
    if (Platform.isWindows) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    heard.clear();
    write('drive/b.txt');
    await hears(['drive/b.txt']);
  }, testOn: 'linux || mac-os || windows');

  test('a folder that has to be opened first', () async {
    final opened = <String>[];
    watcher = LocalComputerFolderWatcher(
      openFolders: (folders) async => opened.addAll(folders),
      mounts: () async => 'https://quark.local/dav ${docs.path}/Quark fuse rw',
      batchEvery: const Duration(milliseconds: 20),
    );
    Directory('${docs.path}/Quark').createSync();
    await watch();
    expect(opened, [docs.path]);
    write('Quark/a.txt');
    write('b.txt');
    await hears(['b.txt']);
    expect(heard, isNot(contains('${docs.path}/Quark/a.txt')));
  }, testOn: 'linux || mac-os || windows');

  test('nothing when stopped while it was starting', () async {
    final starting = watch();
    await watcher.stop();
    await starting;
    write('a.txt');
    await hearsNothing();
  }, testOn: 'linux || mac-os || windows');

  test('nothing more once stopped', () async {
    await watch();
    await watcher.stop();
    write('a.txt');
    await hearsNothing();
    expect(limits, 0);
  }, testOn: 'linux || mac-os || windows');
}
