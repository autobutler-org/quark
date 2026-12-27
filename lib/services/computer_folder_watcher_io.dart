// cspell:ignore ENOSPC EMFILE inotify FSEvents

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:quark/services/computer_backup_files_io.dart';
import 'package:quark/services/computer_folder_access.dart';
import 'package:quark/services/computer_folder_watcher.dart';
import 'package:quark/services/windows_files_io.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';
import 'package:quark/utils/windows_paths.dart';

/// The desktop app's [ComputerFolderWatcher].
ComputerFolderWatcher computerFolderWatcher() {
  if (!Platform.isMacOS) return LocalComputerFolderWatcher();
  const access = ComputerFolderAccess();
  return LocalComputerFolderWatcher(
    openFolders: access.open,
    mounts: access.mounts,
  );
}

/// Watches this computer's folders (#5575).
///
/// Linux watches one folder at a time, so each gets its own watch. macOS
/// and Windows watch an added folder with everything in it (#5683, #5684). Setting
/// those up and hearing about every write happen in an isolate, which hands
/// over what changed once a second: unpacking an archive of ten thousand files
/// must not hold up the screen.
class LocalComputerFolderWatcher implements ComputerFolderWatcher {
  /// Creates a watcher. A test passes shorter times. [openFolders] is called
  /// before folders are watched, for a system that has to be asked first, and
  /// [mounts] is the text of `/proc/self/mounts`.
  LocalComputerFolderWatcher({
    this.openFolders,
    this.mounts = LocalComputerBackupFiles.readMounts,
    this.batchEvery = ComputerBackupConfig.watchBatchInterval,
    this.lookForMissingEvery = ComputerBackupConfig.missingFolderInterval,
  });

  /// Makes folders readable before they are watched. Null when they are.
  final Future<void> Function(List<String> folders)? openFolders;

  /// What says where network drives are.
  final Future<String> Function() mounts;

  /// How long changes are gathered before they are reported.
  final Duration batchEvery;

  /// How often a folder that is missing is looked for.
  final Duration lookForMissingEvery;

  _Watcher? _watcher;

  @override
  Future<void> watch(
    List<String> folders, {
    required void Function(Set<String> paths) onChanged,
    required void Function() onLimit,
  }) async {
    _watcher?.stop();
    final watcher = _watcher = _Watcher(onChanged, onLimit);
    await openFolders?.call(folders);
    final drives = networkMounts(await mounts());
    if (watcher.isStopped) return watcher.port.close();
    await Isolate.spawn(
      _Watch.run,
      (watcher.port.sendPort, folders, drives, batchEvery, lookForMissingEvery),
      onExit: watcher.port.sendPort,
      debugName: 'computer folder watcher',
    );
    await watcher.ready.future;
  }

  @override
  Future<void> stop() async {
    _watcher?.stop();
    _watcher = null;
  }
}

/// This side of one isolate.
class _Watcher {
  _Watcher(this.onChanged, this.onLimit) {
    port.listen(_hear);
  }

  final void Function(Set<String> paths) onChanged;
  final void Function() onLimit;
  final ReceivePort port = ReceivePort();
  final Completer<void> ready = Completer();
  SendPort? _isolate;
  bool _stopped = false;

  bool get isStopped => _stopped;

  void _hear(Object? message) {
    switch (message) {
      case final SendPort isolate:
        _isolate = isolate;
        // Stopped while it was starting.
        if (_stopped) isolate.send(null);
      case final Set<String> paths when !_stopped:
        onChanged(paths);
      case _Said.ready:
        _settle();
      case _Said.limit when !_stopped:
        stop();
        onLimit();
      case null:
        // The isolate ended.
        port.close();
        _settle();
    }
  }

  void _settle() {
    if (!ready.isCompleted) ready.complete();
  }

  void stop() {
    if (_stopped) return;
    _stopped = true;
    _isolate?.send(null);
    _settle();
  }
}

enum _Said { ready, limit }

/// The isolate's side.
class _Watch {
  _Watch(
    this.to,
    this.roots,
    this.networkDrives,
    this.batchEvery,
    this.lookForMissingEvery,
  );

  static Future<void> run(
    (SendPort, List<String>, Set<String>, Duration, Duration) start,
  ) async {
    final (to, roots, drives, batchEvery, lookForMissingEvery) = start;
    final watch = _Watch(to, roots, drives, batchEvery, lookForMissingEvery);
    final orders = ReceivePort();
    orders.listen((_) {
      watch.close();
      orders.close();
    });
    to.send(orders.sendPort);
    await watch.open();
  }

  final SendPort to;
  final List<String> roots;
  final Set<String> networkDrives;
  final Duration batchEvery;
  final Duration lookForMissingEvery;

  final Map<String, StreamSubscription<FileSystemEvent>> _watched = {};
  Set<String> _changed = {};
  Timer? _batch;
  Timer? _lookForMissing;
  bool _closed = false;

  Future<void> open() async {
    roots.forEach(_add);
    // The system says a watch was refused through the watch's own stream, a
    // moment later.
    await Future<void>.delayed(Duration.zero);
    if (_closed) return;
    to.send(_Said.ready);
    _lookForMissing = Timer.periodic(lookForMissingEvery, (_) {
      for (final root in roots) {
        if (!_watched.containsKey(root) && Directory(root).existsSync()) {
          _add(root);
          _report(root);
        }
      }
    });
  }

  void close() {
    _closed = true;
    _batch?.cancel();
    _lookForMissing?.cancel();
    for (final watch in _watched.values) {
      unawaited(watch.cancel());
    }
    _watched.clear();
  }

  /// Whether one watch covers everything inside a folder.
  static final bool _watchesTree = Platform.isMacOS || Platform.isWindows;

  /// Watches the folder at [path] and every one inside it that a scan reads.
  void _add(String path) {
    if (_watchesTree) return _addTree(path);
    final folders = [path];
    while (folders.isNotEmpty && !_closed) {
      final folder = folders.removeLast();
      if (_watched.containsKey(folder)) continue;
      final List<FileSystemEntity> entries;
      try {
        // Watched before it is listed, so that a folder made in between is
        // not missed.
        _watched[folder] = Directory(folder).watch().listen(
          (event) => _onEvent(folder, event),
          onError: (Object e) => _onError(folder, e),
          onDone: () => _watched.remove(folder)?.cancel(),
        );
        entries = Directory(folder).listSync(followLinks: false);
      } on FileSystemException catch (e) {
        _onError(folder, e);
        continue;
      }
      for (final entity in entries.whereType<Directory>()) {
        if (_reads(entity.path)) folders.add(entity.path);
      }
    }
  }

  /// Watches the added folder [root] and all that is in it at once. When
  /// Windows could not keep up with the changes it ends the watch, and the
  /// folder is watched and read again as one that was missing is.
  void _addTree(String root) {
    // macOS accepts a watch on a folder that is not there, and never says a
    // thing about it.
    if (!Directory(root).existsSync()) return;
    _watched[root] = Directory(Platform.isWindows ? toWindowsPath(root) : root)
        .watch(recursive: true)
        .listen(
          (event) => _onTreeEvent(root, event),
          onError: (Object e) => _onError(root, e),
          onDone: () => _watched.remove(root)?.cancel(),
        );
  }

  void _onTreeEvent(String root, FileSystemEvent event) {
    _reportIn(root, event.path, event);
    if (event case FileSystemMoveEvent(:final destination?)) {
      _reportIn(root, destination, event);
    }
  }

  /// Reports [reported], unless it is in a folder of [root] that no scan reads.
  void _reportIn(String root, String reported, FileSystemEvent event) {
    final path = Platform.isWindows ? fromWindowsPath(reported) : reported;
    // A folder's own times change with what is in it, which is reported by
    // itself.
    if (path == root ||
        event is FileSystemModifyEvent &&
            (Platform.isWindows
                ? WindowsFiles.find(path)?.type ==
                      FileSystemEntityType.directory
                : event.isDirectory)) {
      return;
    }
    // Whether a scan goes into every folder on the way.
    for (
      var slash = path.indexOf('/', root.length + 1);
      slash > 0;
      slash = path.indexOf('/', slash + 1)
    ) {
      if (!_reads(path.substring(0, slash))) return;
    }
    _report(path);
  }

  bool _reads(String folder) =>
      !isHiddenName(_nameOf(folder)) &&
      !networkDrives.contains(folder) &&
      !isRebuildableFolder(
        _nameOf(folder),
        (file) => File('$folder/$file').existsSync(),
      );

  static String _nameOf(String path) =>
      path.substring(path.lastIndexOf('/') + 1);

  static bool _matters(String path) =>
      !isHiddenName(_nameOf(path)) && !isTemporaryName(_nameOf(path));

  /// Stops watching the folder at [path] and every one inside it. A folder
  /// that is moved goes on being watched under its old path otherwise.
  void _remove(String path) {
    if (!_watched.containsKey(path)) return;
    _watched.removeWhere((folder, watch) {
      if (!isWithin(folder, path)) return false;
      unawaited(watch.cancel());
      return true;
    });
  }

  void _onEvent(String folder, FileSystemEvent event) {
    switch (event) {
      case FileSystemModifyEvent(:final path):
        // A folder's own times change with what is in it, which is reported
        // by itself.
        if (path != folder && !_watched.containsKey(path)) _report(path);
      case FileSystemCreateEvent(:final path):
        _arrived(path);
      case FileSystemDeleteEvent(:final path):
        _remove(path);
        _report(path);
      case FileSystemMoveEvent(:final path, :final destination):
        _remove(path);
        _report(path);
        if (destination != null) _arrived(destination);
    }
  }

  void _arrived(String path) {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
            FileSystemEntityType.directory &&
        _reads(path)) {
      _add(path);
    }
    _report(path);
  }

  void _onError(String folder, Object error) {
    // ENOSPC is no more watches, and EMFILE no more programs that watch.
    if (error is FileSystemException &&
        const {28, 24}.contains(error.osError?.errorCode)) {
      if (_closed) return;
      // The ones it did get are given back: other programs share the limit.
      close();
      to.send(_Said.limit);
      return;
    }
    unawaited(_watched.remove(folder)?.cancel());
  }

  void _report(String path) {
    if (_closed || !_matters(path)) return;
    _changed.add(path);
    _batch ??= Timer(batchEvery, () {
      _batch = null;
      to.send(_changed);
      _changed = {};
    });
  }
}
