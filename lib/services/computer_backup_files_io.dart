import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/services/computer_backup_files_macos.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/services/upload_chunk_source_io.dart';
import 'package:quark/utils/cloud_only_file.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';
import 'package:quark/utils/reading_device_name.dart';

/// The desktop app's [ComputerBackupFiles].
ComputerBackupFiles computerBackupFiles() => Platform.isMacOS
    ? MacComputerBackupFiles()
    : const LocalComputerBackupFiles();

/// Reads this computer's folders (#5574).
///
/// Listing folders and hashing large files happen away from the screen's own
/// thread, so the app stays usable while a hundred thousand files are read.
class LocalComputerBackupFiles implements ComputerBackupFiles {
  /// Creates a reader. A test passes its own [home], [mounts], the text of
  /// `/proc/self/mounts`, and [isCloudOnly], which says whether reading a file
  /// would download it.
  const LocalComputerBackupFiles({
    String? home,
    Future<String> Function() mounts = readMounts,
    bool Function(String path) isCloudOnly = isCloudOnlyFile,
  }) : _home = home,
       _mounts = mounts,
       _isCloudOnly = isCloudOnly;

  final String? _home;
  final Future<String> Function() _mounts;
  final bool Function(String path) _isCloudOnly;

  /// Files at or over this size are hashed in an isolate. Starting one costs
  /// more than hashing a smaller file does.
  static const int _isolateHashBytes = 1024 * 1024;

  /// The text of `/proc/self/mounts`, empty on a system without it.
  static Future<String> readMounts() async {
    try {
      return await File('/proc/self/mounts').readAsString();
    } on FileSystemException {
      return '';
    }
  }

  String get _homePath {
    final home = _home ?? Platform.environment['HOME'] ?? '';
    return home.isEmpty ? '' : _real(home) ?? home;
  }

  /// [path] with its links resolved, null when it is not there.
  static String? _real(String path) {
    try {
      return Directory(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<String> computerName() => readingDeviceName();

  @override
  Future<Map<ComputerFolderShortcut, String>> shortcuts() async => {
    for (final (shortcut, name) in const [
      (ComputerFolderShortcut.downloads, 'DOWNLOAD'),
      (ComputerFolderShortcut.documents, 'DOCUMENTS'),
    ])
      shortcut: ?await _userFolder(name),
  };

  /// Where the desktop keeps the folder [name], which can be moved and is
  /// named in the person's own language. Null when it is not set up, which
  /// the system answers with the home folder.
  Future<String?> _userFolder(String name) async {
    try {
      final result = await Process.run('xdg-user-dir', [name]);
      final path = '${result.stdout}'.trim().replaceFirst(RegExp(r'/+$'), '');
      final home = _home ?? Platform.environment['HOME'];
      return result.exitCode != 0 || path.isEmpty || path == home ? null : path;
    } on ProcessException {
      return null;
    }
  }

  @override
  Future<String?> chooseFolder({String? startIn}) =>
      FilePicker.getDirectoryPath(
        dialogTitle: 'Choose a folder to back up',
        initialDirectory: startIn,
      );

  @override
  Future<({String? path, ComputerFolderRefusal? refusal})> checkFolder(
    String path, {
    required List<String> added,
  }) async {
    final real = _real(path);
    if (real == null) {
      return (path: null, refusal: ComputerFolderRefusal.missing);
    }
    final refusal = _refusal(real, added, networkMounts(await _mounts()));
    return (path: refusal == null ? real : null, refusal: refusal);
  }

  ComputerFolderRefusal? _refusal(
    String path,
    List<String> added,
    Set<String> networkMounts,
  ) {
    final home = _homePath;
    final inHome = home.isNotEmpty && isWithin(path, home) && path != home;
    // A Quark that runs on this computer keeps its files in the home of the
    // person who started it. One the system starts is under /var.
    final quarkData = '$home/quark/data';
    if (networkMounts.any((mount) => isWithin(path, mount))) {
      return ComputerFolderRefusal.networkDrive;
    }
    if (home.isNotEmpty && isWithin(home, path)) {
      return path == '/'
          ? ComputerFolderRefusal.system
          : ComputerFolderRefusal.home;
    }
    if (!inHome && isSystemFolder(path)) return ComputerFolderRefusal.system;
    final visible = inHome ? path.substring(home.length) : path;
    if (visible.split('/').any(isHiddenName)) {
      return ComputerFolderRefusal.hidden;
    }
    if (isWithin(path, quarkData) ||
        (isWithin(quarkData, path) && Directory(quarkData).existsSync())) {
      return ComputerFolderRefusal.quarkData;
    }
    if (added.any((other) => isWithin(path, other) || isWithin(other, path))) {
      return ComputerFolderRefusal.overlaps;
    }
    return null;
  }

  @override
  Future<ComputerBackupScan> scan(
    List<String> folders, {
    int maxFiles = ComputerBackupConfig.maxFiles,
    Map<String, Set<String>>? only,
  }) async {
    final drives = networkMounts(await _mounts());
    final isCloudOnly = _isCloudOnly;
    return Isolate.run(
      () => _Scan(maxFiles, drives, isCloudOnly).run(folders, only),
    );
  }

  @override
  Future<Set<String>> gone(List<ComputerFile> files) async =>
      files.isEmpty ? const {} : Isolate.run(() => _gone(files));

  static Set<String> _gone(List<ComputerFile> files) {
    // Files are renamed a folder at a time, so each folder is read once.
    final names = <String, Set<String>?>{};
    Set<String>? list(String folder) => names.putIfAbsent(
      folder,
      () => _Scan.list(folder)?.map((entity) => entity.path).toSet(),
    );
    bool isGone(ComputerFile file) {
      var path = file.folder;
      for (final name in file.relativePath.split('/')) {
        final inside = list(path);
        if (inside == null) return false;
        path = '$path/$name';
        if (!inside.contains(path)) return true;
      }
      return false;
    }

    return {
      for (final file in files)
        if (isGone(file)) file.path,
    };
  }

  @override
  Future<String> hash(String path, {required int size}) async {
    // It may have left the computer since the scan.
    if (_isCloudOnly(path)) {
      throw FileSystemException('Only in the cloud', path);
    }
    return size < _isolateHashBytes
        ? _hash(path)
        : Isolate.run(() => _hash(path));
  }

  static Future<String> _hash(String path) async =>
      (await sha256.bind(File(path).openRead()).first).toString();

  @override
  Future<ComputerFile?> look(ComputerFile file) async {
    final stat = await FileStat.stat(file.path);
    return stat.type == FileSystemEntityType.file
        ? ComputerFile(
            folder: file.folder,
            relativePath: file.relativePath,
            size: stat.size,
            modified: stat.modified.microsecondsSinceEpoch,
          )
        : null;
  }

  @override
  Future<UploadChunkSource?> open(String path) async =>
      _isCloudOnly(path) ? null : FileUploadChunkSource.open(path);
}

/// One pass over the added folders. It runs in its own isolate, so it reads
/// folders one after another without waiting on anything else.
class _Scan {
  _Scan(this.maxFiles, this.networkDrives, this.isCloudOnly);

  final int maxFiles;
  final Set<String> networkDrives;
  final bool Function(String path) isCloudOnly;
  final List<ComputerFile> files = [];
  final ComputerBackupSkips skips = ComputerBackupSkips();

  /// Of the folder being read: how many files were over the limit, and what
  /// inside it could not be opened.
  int leftOut = 0;
  Set<String> unreadable = {};

  ComputerBackupScan run(
    List<String> folders,
    Map<String, Set<String>>? only,
  ) => ComputerBackupScan(
    folders: [
      for (final folder in folders)
        if (only == null)
          _folder(folder, null)
        else if (only[folder] case final paths?)
          _folder(folder, paths),
    ],
    files: files,
    skips: skips,
  );

  ComputerFolderScan _folder(String folder, Set<String>? only) {
    leftOut = 0;
    unreadable = {};
    final entries = list(folder);
    final state = entries != null
        ? ComputerFolderState.read
        : FileSystemEntity.typeSync(folder) == FileSystemEntityType.notFound
        ? ComputerFolderState.missing
        : ComputerFolderState.unreadable;
    if (entries != null) {
      if (only == null || only.contains('')) {
        _read(folder, '', entries);
      } else {
        _readOnly(folder, only);
      }
    }
    return ComputerFolderScan(
      path: folder,
      state: state,
      leftOut: leftOut,
      unreadable: unreadable,
    );
  }

  /// What is in the folder at [path], by name so that every scan goes in the
  /// same order. Null when it cannot be opened.
  static List<FileSystemEntity>? list(String path) {
    try {
      return Directory(path).listSync(followLinks: false)
        ..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException {
      return null;
    }
  }

  /// Takes in what is at each of [paths] in [folder], if a scan of the whole
  /// folder would.
  void _readOnly(String folder, Set<String> paths) {
    // Whether a scan goes into each folder on the way.
    final entered = <String, bool>{'': true};
    bool enters(String inside) => entered.putIfAbsent(inside, () {
      final (parent, name) = _split(inside);
      final path = '$folder/$inside';
      return enters(parent) &&
          !isHiddenName(name) &&
          !networkDrives.contains(path) &&
          FileSystemEntity.typeSync(path, followLinks: false) ==
              FileSystemEntityType.directory &&
          !isRebuildableFolder(name, (f) => File('$path/$f').existsSync());
    });

    for (final inside in paths.toList()..sort()) {
      final (parent, name) = _split(inside);
      // Read with the folder it is in.
      if (_ancestors(inside).any(paths.contains)) continue;
      if (isHiddenName(name) || !enters(parent)) continue;
      final path = '$folder/$inside';
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      if (type == FileSystemEntityType.link) {
        _skip(path, ComputerBackupSkip.link);
      } else if (type == FileSystemEntityType.directory) {
        _readFolder(folder, inside, name, path);
      } else {
        _readFile(folder, inside, name, path);
      }
    }
  }

  static (String parent, String name) _split(String inside) {
    final slash = inside.lastIndexOf('/');
    return slash < 0
        ? ('', inside)
        : (inside.substring(0, slash), inside.substring(slash + 1));
  }

  static Iterable<String> _ancestors(String inside) sync* {
    for (
      var slash = inside.lastIndexOf('/');
      slash > 0;
      slash = inside.lastIndexOf('/', slash - 1)
    ) {
      yield inside.substring(0, slash);
    }
  }

  /// Takes in [entries], what is in the folder at [inside] of [folder].
  void _read(String folder, String inside, List<FileSystemEntity> entries) {
    for (final entity in entries) {
      final name = entity.path.substring(entity.path.lastIndexOf('/') + 1);
      if (isCloudPlaceholder(name)) {
        _skip(entity.path, ComputerBackupSkip.cloudOnly);
      }
      if (isHiddenName(name)) continue;
      final relativePath = inside.isEmpty ? name : '$inside/$name';
      switch (entity) {
        case Link():
          _skip(entity.path, ComputerBackupSkip.link);
        case Directory():
          _readFolder(folder, relativePath, name, entity.path);
        case _:
          _readFile(folder, relativePath, name, entity.path);
      }
    }
  }

  void _readFolder(
    String folder,
    String relativePath,
    String name,
    String path,
  ) {
    if (networkDrives.contains(path)) {
      return _skip(path, ComputerBackupSkip.networkDrive);
    }
    if (isCloudOnly(path)) {
      // Listing it would fetch the list, so it counts as one and says nothing
      // about the files in it.
      unreadable.add(relativePath);
      return _skip(path, ComputerBackupSkip.cloudOnly);
    }
    final entries = list(path);
    if (entries == null) {
      unreadable.add(relativePath);
      return _skip(path, ComputerBackupSkip.unreadable);
    }
    if (isRebuildableFolder(name, (f) => File('$path/$f').existsSync())) {
      return _skip(path, ComputerBackupSkip.rebuildable);
    }
    _read(folder, relativePath, entries);
  }

  void _readFile(String folder, String relativePath, String name, String path) {
    if (isTemporaryName(name)) return;
    final stat = FileStat.statSync(path);
    switch (stat.type) {
      case FileSystemEntityType.file:
        break;
      case FileSystemEntityType.notFound:
        // The folder lists it, but its details can't be read.
        unreadable.add(relativePath);
        return _skip(path, ComputerBackupSkip.unreadable);
      default:
        // A pipe, a socket or a device holds nothing to copy, and opening
        // one can wait forever.
        return;
    }
    if (stat.size == 0) return _skip(path, ComputerBackupSkip.empty);
    if (isCloudOnly(path)) return _skip(path, ComputerBackupSkip.cloudOnly);
    if (stat.size > ComputerBackupConfig.maxFileBytes) {
      return _skip(path, ComputerBackupSkip.tooLarge);
    }
    if (files.length >= maxFiles) {
      leftOut++;
      return;
    }
    files.add(
      ComputerFile(
        folder: folder,
        relativePath: relativePath,
        size: stat.size,
        modified: stat.modified.microsecondsSinceEpoch,
      ),
    );
  }

  void _skip(String path, ComputerBackupSkip reason) => skips.add(path, reason);
}
