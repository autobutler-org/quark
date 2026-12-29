// cspell:ignore USERPROFILE

import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/services/computer_backup_files_macos.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/services/upload_chunk_source_io.dart';
import 'package:quark/services/windows_files_io.dart';
import 'package:quark/utils/cloud_only_file.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';
import 'package:quark/utils/reading_device_name.dart';
import 'package:quark/utils/windows_paths.dart';

/// The desktop app's [ComputerBackupFiles].
ComputerBackupFiles computerBackupFiles() => Platform.isMacOS
    ? MacComputerBackupFiles()
    : const LocalComputerBackupFiles();

/// Reads this computer's folders (#5574).
///
/// Listing folders and hashing large files happen away from the screen's own
/// thread, so the app stays usable while a hundred thousand files are read.
///
/// On Windows a path has `/` between names here too, and [WindowsFiles] lists
/// the folders (#5684).
class LocalComputerBackupFiles implements ComputerBackupFiles {
  /// Creates a reader. A test passes its own [home], [mounts], the text of
  /// `/proc/self/mounts`, and [isCloudOnly], which says whether reading a file
  /// would download it.
  const LocalComputerBackupFiles({
    String? home,
    Future<String> Function() mounts = readMounts,
    bool Function(String path) isCloudOnly = _isOnlyInCloud,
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

  /// [path] as this system takes it, however long it is.
  static String _native(String path) =>
      Platform.isWindows ? toWindowsPath(path) : path;

  String get _homePath {
    final home =
        _home ??
        Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ??
        '';
    return home.isEmpty ? '' : _real(home) ?? home;
  }

  /// [path] with its links resolved, null when it is not there.
  static String? _real(String path) {
    try {
      final real = Directory(path).resolveSymbolicLinksSync();
      return Platform.isWindows ? fromWindowsPath(real) : real;
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<String> computerName() => readingDeviceName();

  @override
  Future<Map<ComputerFolderShortcut, String>> shortcuts() async =>
      Platform.isWindows
      ? {
          ComputerFolderShortcut.downloads: ?await _knownFolder(
            getDownloadsDirectory,
          ),
          ComputerFolderShortcut.documents: ?await _knownFolder(
            getApplicationDocumentsDirectory,
          ),
        }
      : {
          for (final (shortcut, name) in const [
            (ComputerFolderShortcut.downloads, 'DOWNLOAD'),
            (ComputerFolderShortcut.documents, 'DOCUMENTS'),
          ])
            shortcut: ?await _userFolder(name),
        };

  /// Where Windows keeps the folder [get] asks for, which may be moved to
  /// another drive or into OneDrive.
  static Future<String?> _knownFolder(Future<Directory?> Function() get) async {
    try {
      final folder = await get();
      return folder == null ? null : _real(folder.path);
    } on MissingPlatformDirectoryException {
      return null;
    }
  }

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
  Future<String?> chooseFolder({String? startIn}) async {
    final folder = await FilePicker.pickDirectory(
      dialogTitle: 'Choose a folder to back up',
      // The Windows chooser takes no `/`.
      initialDirectory: startIn == null ? null : shownPath(startIn),
    );
    return folder?.toFilePath();
  }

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
    // Windows resolves a drive letter that stands for a network drive.
    if (path.startsWith('//') ||
        networkMounts.any((mount) => isWithin(path, mount))) {
      return ComputerFolderRefusal.networkDrive;
    }
    if (home.isNotEmpty && isWithin(home, path)) {
      return path == '/' || path.endsWith(':')
          ? ComputerFolderRefusal.system
          : ComputerFolderRefusal.home;
    }
    if (!inHome &&
        (isSystemFolder(path) || path == Platform.environment['SystemDrive'])) {
      return ComputerFolderRefusal.system;
    }
    if (_isInHidden(path, inHome ? home : '')) {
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

  /// Whether [path], or a folder it is in, is hidden. The ones that hold
  /// [home] don't count.
  static bool _isInHidden(String path, String home) {
    for (
      var at = path;
      at != home && at.contains('/');
      at = at.substring(0, at.lastIndexOf('/'))
    ) {
      if (isHiddenName(at.substring(at.lastIndexOf('/') + 1)) ||
          (Platform.isWindows && (WindowsFiles.find(at)?.isHidden ?? false))) {
        return true;
      }
    }
    return false;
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
      () => _Scan.list(folder)?.map((entry) => entry.name).toSet(),
    );
    bool isGone(ComputerFile file) {
      var path = file.folder;
      for (final name in file.relativePath.split('/')) {
        final inside = list(path);
        if (inside == null) return false;
        if (!inside.contains(name)) return true;
        path = '$path/$name';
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
      (await sha256.bind(readFileBytes(_native(path))).first).toString();

  /// Whether reading the file at [path] would download it, on this system.
  static bool _isOnlyInCloud(String path) => Platform.isWindows
      ? WindowsFiles.find(path)?.isCloudOnly ?? false
      : isCloudOnlyFile(path);

  @override
  Future<ComputerFile?> look(ComputerFile file) async {
    // A file whose name changed only by case is no longer the one asked for,
    // though Windows would find it.
    if (Platform.isWindows &&
        WindowsFiles.findIn(file.folder, file.relativePath) == null) {
      return null;
    }
    final stat = await FileStat.stat(_native(file.path));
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
      _isCloudOnly(path) ? null : FileUploadChunkSource.open(_native(path));
}

/// One thing in a folder. On Windows, [details] has all there is to know
/// about it.
class _Entry {
  const _Entry(this.name, this.type, [this.details]);

  _Entry.windows(WindowsEntry entry) : this(entry.name, entry.type, entry);

  final String name;
  final FileSystemEntityType type;
  final WindowsEntry? details;

  bool get isHidden => isHiddenName(name) || (details?.isHidden ?? false);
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
        : FileSystemEntity.typeSync(LocalComputerBackupFiles._native(folder)) ==
              FileSystemEntityType.notFound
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
  static List<_Entry>? list(String path) {
    final List<_Entry>? entries;
    if (Platform.isWindows) {
      entries = WindowsFiles.list(path)?.map(_Entry.windows).toList();
    } else {
      try {
        entries = [
          for (final entity in Directory(path).listSync(followLinks: false))
            _Entry(
              entity.path.substring(entity.path.lastIndexOf('/') + 1),
              switch (entity) {
                Link() => FileSystemEntityType.link,
                Directory() => FileSystemEntityType.directory,
                _ => FileSystemEntityType.file,
              },
            ),
        ];
      } on FileSystemException {
        return null;
      }
    }
    return entries?..sort((a, b) => a.name.compareTo(b.name));
  }

  /// What is at [path], null when nothing is.
  static _Entry? _find(String path) {
    if (Platform.isWindows) {
      final entry = WindowsFiles.find(path);
      return entry == null ? null : _Entry.windows(entry);
    }
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    return type == FileSystemEntityType.notFound
        ? null
        : _Entry(path.substring(path.lastIndexOf('/') + 1), type);
  }

  /// Takes in what is at each of [paths] in [folder], if a scan of the whole
  /// folder would.
  void _readOnly(String folder, Set<String> paths) {
    // Whether a scan goes into each folder on the way.
    final entered = <String, bool>{'': true};
    bool enters(String inside) => entered.putIfAbsent(inside, () {
      final (parent, name) = _split(inside);
      final path = '$folder/$inside';
      if (!enters(parent) ||
          isHiddenName(name) ||
          networkDrives.contains(path)) {
        return false;
      }
      final entry = _find(path);
      return entry != null &&
          !entry.isHidden &&
          entry.type == FileSystemEntityType.directory &&
          !isRebuildableFolder(name, (f) => File('$path/$f').existsSync());
    });

    for (final inside in paths.toList()..sort()) {
      final (parent, name) = _split(inside);
      // Read with the folder it is in.
      if (_ancestors(inside).any(paths.contains)) continue;
      if (isHiddenName(name) || !enters(parent)) continue;
      final entry = _find('$folder/$inside');
      if (entry != null) _take(folder, inside, entry);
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
  void _read(String folder, String inside, List<_Entry> entries) {
    for (final entry in entries) {
      _take(
        folder,
        inside.isEmpty ? entry.name : '$inside/${entry.name}',
        entry,
      );
    }
  }

  /// Takes in [entry], which is at [relativePath] of [folder].
  void _take(String folder, String relativePath, _Entry entry) {
    final path = '$folder/$relativePath';
    if (isCloudPlaceholder(entry.name)) {
      _skip(path, ComputerBackupSkip.cloudOnly);
    }
    if (entry.isHidden) return;
    switch (entry.type) {
      case FileSystemEntityType.link:
        _skip(path, ComputerBackupSkip.link);
      case FileSystemEntityType.directory:
        _readFolder(folder, relativePath, entry, path);
      default:
        _readFile(folder, relativePath, entry, path);
    }
  }

  void _readFolder(
    String folder,
    String relativePath,
    _Entry entry,
    String path,
  ) {
    if (networkDrives.contains(path)) {
      return _skip(path, ComputerBackupSkip.networkDrive);
    }
    // On Windows a folder is always listed, and each file in it says for itself.
    if (entry.details == null && isCloudOnly(path)) {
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
    if (isRebuildableFolder(entry.name, (f) => File('$path/$f').existsSync())) {
      return _skip(path, ComputerBackupSkip.rebuildable);
    }
    _read(folder, relativePath, entries);
  }

  void _readFile(
    String folder,
    String relativePath,
    _Entry entry,
    String path,
  ) {
    if (isTemporaryName(entry.name)) return;
    final int size;
    final int modified;
    if (entry.details case final details?) {
      (size, modified) = (details.size, details.modified);
    } else {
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
      (size, modified) = (stat.size, stat.modified.microsecondsSinceEpoch);
    }
    if (size == 0) return _skip(path, ComputerBackupSkip.empty);
    if (entry.details?.isCloudOnly ?? isCloudOnly(path)) {
      // It is there, so its copy on the Quark is no renamed file's.
      unreadable.add(relativePath);
      return _skip(path, ComputerBackupSkip.cloudOnly);
    }
    if (size > ComputerBackupConfig.maxFileBytes) {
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
        size: size,
        modified: modified,
      ),
    );
  }

  void _skip(String path, ComputerBackupSkip reason) => skips.add(path, reason);
}
