import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/file_node.dart';

FileNode _dir(String path, {String serial = ''}) {
  final clean = path.replaceAll(RegExp(r'^/+|/+$'), '');
  final name = clean.split('/').last;
  return FileNode(
    name: name,
    size: 0,
    isDir: true,
    deviceName: serial.isEmpty ? '' : 'Drive $serial',
    devicePath: '',
    deviceSerial: serial,
    dirPath: '$clean/',
  );
}

FileNode _file(String path, {int size = 10, String serial = ''}) {
  final clean = path.replaceAll(RegExp(r'^/+|/+$'), '');
  final name = clean.split('/').last;
  return FileNode(
    name: name,
    size: size,
    isDir: false,
    deviceName: serial.isEmpty ? '' : 'Drive $serial',
    devicePath: '',
    deviceSerial: serial,
    dirPath: clean,
  );
}

List<String> _entryLabels(FileTreeController controller) => [
  for (final entry in controller.entries)
    switch (entry) {
      FileTreeNodeEntry(:final node, :final depth) =>
        '${'  ' * depth}${node.name}',
      FileTreeEmptyEntry(:final depth) => '${'  ' * depth}<empty>',
      FileTreeErrorEntry(:final depth) => '${'  ' * depth}<error>',
    },
];

/// Unit tests for [FileTreeController] (#3242): lazy folder loading, caching,
/// empty/error rows, stale-async guards, sorting, optimistic mutations,
/// refresh reconciliation, and host resets.
void main() {
  test(
    'lazily loads folders once, caches on collapse, and collapses all',
    () async {
      final calls = <String>[];
      final controller = FileTreeController(
        fetchFiles: (path, {serials}) async {
          calls.add(path);
          return switch (path) {
            '/work' => [_dir('work/sub'), _file('work/spec.md')],
            '/work/sub' => [_file('work/sub/deep.txt')],
            _ => const [],
          };
        },
      );
      addTearDown(controller.dispose);

      final workDir = _dir('work');
      controller.syncRootFiles('', [workDir, _file('readme.md')]);
      expect(calls, isEmpty);
      expect(_entryLabels(controller), ['work', 'readme.md']);

      await controller.toggleFolder(workDir);
      expect(calls, ['/work']);
      expect(_entryLabels(controller), [
        'work',
        '  sub',
        '  spec.md',
        'readme.md',
      ]);

      await controller.toggleFolder(_dir('work/sub'));
      expect(calls, ['/work', '/work/sub']);
      expect(_entryLabels(controller), [
        'work',
        '  sub',
        '    deep.txt',
        '  spec.md',
        'readme.md',
      ]);

      // Collapse and reopen uses the cached children without a duplicate fetch.
      await controller.toggleFolder(workDir);
      expect(_entryLabels(controller), ['work', 'readme.md']);

      await controller.toggleFolder(workDir);
      expect(calls, ['/work', '/work/sub']);
      expect(_entryLabels(controller), [
        'work',
        '  sub',
        '    deep.txt',
        '  spec.md',
        'readme.md',
      ]);

      controller.collapseAll();
      expect(controller.hasExpandedFolders, isFalse);
      expect(_entryLabels(controller), ['work', 'readme.md']);
    },
  );

  test(
    'renders empty and error entries and allows retrying failed loads',
    () async {
      var failFolder = true;
      final controller = FileTreeController(
        fetchFiles: (path, {serials}) async {
          if (path == '/broken') {
            if (failFolder) throw StateError('boom');
            return [_file('broken/recovered.txt')];
          }
          return const [];
        },
      );
      addTearDown(controller.dispose);

      final emptyDir = _dir('empty');
      final brokenDir = _dir('broken');
      controller.syncRootFiles('', [brokenDir, emptyDir]);

      await controller.toggleFolder(emptyDir);
      await controller.toggleFolder(brokenDir);
      expect(_entryLabels(controller), [
        'broken',
        '  <error>',
        'empty',
        '  <empty>',
      ]);

      failFolder = false;
      await controller.loadFolder('/broken');
      expect(_entryLabels(controller), [
        'broken',
        '  recovered.txt',
        'empty',
        '  <empty>',
      ]);

      controller.syncRootError('', StateError('root failed'));
      expect(controller.rootError, isA<StateError>());
    },
  );

  test(
    'discards stale async folder responses after root or serials change',
    () async {
      final completer = Completer<List<FileNode>>();
      final controller = FileTreeController(
        fetchFiles: (path, {serials}) => completer.future,
      );
      addTearDown(controller.dispose);

      final staleFile = _file('work/stale.txt');
      final docsDir = _dir('work');
      controller.syncRootFiles('', [docsDir]);
      controller.selectFile(staleFile);

      final pendingToggle = controller.toggleFolder(docsDir);

      // Switch root while `/work` is still in flight.
      controller.configure(
        rootPath: '/other',
        serials: const ['S1'],
        sortColumn: SortColumn.name,
        sortDirection: SortDirection.asc,
      );
      expect(controller.selectedFile, isNull);

      completer.complete([staleFile]);
      await pendingToggle;

      expect(controller.entries, isEmpty);
      expect(controller.hasRootData, isFalse);
    },
  );

  test('sorts every level while keeping directories before files', () async {
    final controller = FileTreeController(
      fetchFiles: (path, {serials}) async => [
        _dir('folder/z_dir'),
        _dir('folder/a_dir'),
        _file('folder/small.txt', size: 5),
        _file('folder/big.txt', size: 500),
      ],
    );
    addTearDown(controller.dispose);

    final folder = _dir('folder');
    controller.syncRootFiles('', [
      folder,
      _file('b.txt', size: 10),
      _file('a.txt', size: 200),
    ]);
    await controller.toggleFolder(folder);

    controller.configure(
      rootPath: '',
      serials: null,
      sortColumn: SortColumn.size,
      sortDirection: SortDirection.desc,
    );
    expect(_entryLabels(controller), [
      'folder',
      '  z_dir',
      '  a_dir',
      '  big.txt',
      '  small.txt',
      'a.txt',
      'b.txt',
    ]);

    controller.configure(
      rootPath: '',
      serials: null,
      sortColumn: SortColumn.name,
      sortDirection: SortDirection.desc,
    );
    expect(_entryLabels(controller), [
      'folder',
      '  z_dir',
      '  a_dir',
      '  small.txt',
      '  big.txt',
      'b.txt',
      'a.txt',
    ]);
  });

  test('optimistically removes nodes and clears deleted selection', () async {
    final spec = _file('docs/nested/spec.txt');
    final docs = _dir('docs');
    final nested = _dir('docs/nested');
    final controller = FileTreeController(
      fetchFiles: (path, {serials}) async => switch (path) {
        '/docs' => [nested, _file('docs/keep.txt')],
        '/docs/nested' => [spec],
        _ => const [],
      },
    );
    addTearDown(controller.dispose);

    controller.syncRootFiles('', [docs]);
    await controller.toggleFolder(docs);
    await controller.toggleFolder(nested);
    controller.selectFile(spec);

    controller.removeNodeOptimistically(spec);
    expect(controller.selectedFile, isNull);
    expect(_entryLabels(controller), [
      'docs',
      '  nested',
      '    <empty>',
      '  keep.txt',
    ]);

    // Re-select inside `/docs/nested` and delete ancestor `/docs`.
    final other = _file('docs/nested/other.txt');
    controller.selectFile(other);
    controller.removeNodeOptimistically(docs);
    expect(controller.selectedFile, isNull);
    expect(controller.entries, isEmpty);
  });

  test(
    'refreshes expanded folders, supports optimistic folders, and resets on host change',
    () async {
      var version = 1;
      final work = _dir('work');
      final controller = FileTreeController(
        fetchFiles: (path, {serials}) async {
          if (path == '/work') {
            return version == 1
                ? [_file('work/a.txt'), _file('work/b.txt')]
                : [_file('work/b.txt')];
          }
          return const [];
        },
      );
      addTearDown(controller.dispose);

      controller.syncRootFiles('', [work]);
      await controller.toggleFolder(work);
      controller.selectFile(_file('work/a.txt'));

      controller.addFolderOptimistically('/work', 'new_sub');
      expect(_entryLabels(controller), [
        'work',
        '  new_sub',
        '  a.txt',
        '  b.txt',
      ]);

      version = 2;
      await controller.refreshExpandedFolders();
      expect(controller.selectedFile, isNull);
      expect(_entryLabels(controller), ['work', '  b.txt']);

      controller.selectFile(_file('work/b.txt'));
      controller.resetForHostChange();
      expect(controller.hasExpandedFolders, isFalse);
      expect(controller.hasRootData, isFalse);
      expect(controller.selectedFile, isNull);
      expect(controller.entries, isEmpty);
    },
  );

  test('reloadFile counts only for the file in the pane (#5391)', () {
    final controller = FileTreeController(
      fetchFiles: (_, {serials}) async => const [],
    );
    addTearDown(controller.dispose);
    controller.selectFile(_file('a.qdoc'));
    controller.reloadFile(_file('b.qdoc'));
    controller.reloadFile(_file('a.qdoc', serial: 'usb'));
    expect(controller.selectedReloads, 0);
    controller.reloadFile(_file('a.qdoc'));
    expect(controller.selectedReloads, 1);
  });
}
