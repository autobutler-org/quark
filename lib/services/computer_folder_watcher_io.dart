// cspell:ignore ENOSPC EMFILE inotify

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:quark/services/computer_folder_watcher.dart';
import 'package:quark/services/windows_files_io.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';
import 'package:quark/utils/windows_paths.dart';

/// The desktop app's [ComputerFolderWatcher].
ComputerFolderWatcher computerFolderWatcher() => LocalComputerFolderWatcher();

/// Watches this computer's folders (#5575).
///
/// Linux watches one folder at a time, so each gets its own watch. Setting
/// those up and hearing about every write happen in an isolate, which hands
/// over what changed once a second: unpacking an archive of ten thousand files
/// must not hold up the screen. Windows watches a folder with everything in it
/// (#5684).
class LocalComputerFolderWatcher implements ComputerFolderWatcher {
  /// Creates a watcher. A test passes shorter times.
  LocalComputerFolderWatcher({
    this.batchEvery = ComputerBackupConfig.watchBatchInterval,
    this.lookForMissingEvery = ComputerBackupConfig.missingFolderInterval,
  });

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
    await stop();
    final watcher = _watcher = _Watcher(onChanged, onLimit);
    await Isolate.spawn(
      _Watch.run,
      (watcher.port.sendPort, folders, batchEvery, lookForMissingEvery),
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
  _Watch(this.to, this.roots, this.batchEvery, this.lookForMissingEvery);

  static Future<void> run(
    (SendPort, List<String>, Duration, Duration) start,
  ) async {
    final (to, roots, batchEvery, lookForMissingEvery) = start;
    final watch = _Watch(to, roots, batchEvery, lookForMissingEvery);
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
  final Duration batchEvery;
  final Duration lookForMissingEvery;

  final Map<String, StreamSubscription<FileSystemEvent>> _watched = {};
  Set<String> _changed = {};
  Timer? _batch;
  Timer? _lookForMissing;
  Set<String> _networkDrives = const {};
  bool _closed = false;

  Future<void> open() async {
    try {
      _networkDrives = networkMounts(
        await File('/proc/self/mounts').readAsString(),
      );
    } on FileSystemException {
      // Not a system that lists them.
    }
    if (_closed) return;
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

  /// Watches the folder at [path] and every one inside it that a scan reads.
  void _add(String path) {
    if (Platform.isWindows) return _addWhole(path);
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
  void _addWhole(String root) {
    _watched[root] = Directory(toWindowsPath(root))
        .watch(recursive: true)
        .listen(
          (event) => _onWholeEvent(root, event),
          onError: (Object e) => _onError(root, e),
          onDone: () => _watched.remove(root)?.cancel(),
        );
  }

  void _onWholeEvent(String root, FileSystemEvent event) {
    final path = fromWindowsPath(event.path);
    // A folder's own times change with what is in it, which is reported by
    // itself.
    if (event is! FileSystemModifyEvent ||
        WindowsFiles.find(path)?.type != FileSystemEntityType.directory) {
      _reportIn(root, path);
    }
    if (event case FileSystemMoveEvent(:final destination?)) {
      _reportIn(root, fromWindowsPath(destination));
    }
  }

  /// Reports [path], unless it is in a folder of [root] that no scan reads.
  void _reportIn(String root, String path) {
    for (
      var folder = path.substring(0, path.lastIndexOf('/'));
      folder.length > root.length;
      folder = folder.substring(0, folder.lastIndexOf('/'))
    ) {
      if (!_reads(folder)) return;
    }
    _report(path);
  }

  bool _reads(String folder) =>
      !isHiddenName(_nameOf(folder)) &&
      !_networkDrives.contains(folder) &&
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
