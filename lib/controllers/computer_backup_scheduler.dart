import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/computer_conditions.dart';
import 'package:quark/services/computer_folder_watcher.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark_widgets/quark_widgets.dart' show ConnectionMode;

/// Runs folder backup by itself while the app runs (#5575).
///
/// It decides when; [ComputerBackupController] does the backing up, and says
/// no when it must not go ahead. Two things are kept: when every folder is
/// read next, and which files changed and when each has been left alone long
/// enough. One timer waits for whichever comes first, so nothing runs while
/// nothing changes.
///
/// Every folder is read at [start], when the folders or the account change,
/// after the computer wakes, and every
/// [ComputerBackupConfig.scanInterval], or
/// [ComputerBackupConfig.unwatchedScanInterval] once the system allows no
/// more watched folders. A run that could not go on is tried again when the
/// Quark is back in reach, when the network or the battery allows it, and at
/// the latest after [ComputerBackupConfig.retryInterval].
class ComputerBackupScheduler {
  /// Creates a scheduler for [controller].
  ComputerBackupScheduler({
    required ComputerBackupController controller,
    ComputerFolderWatcher Function() watcher = ComputerFolderWatcher.new,
    ComputerConditions? conditions,
    Listenable? connectionChanges,
    ConnectionMode? Function()? connectionMode,
    Listenable? accountChanges,
    DateTime Function() now = DateTime.now,
  }) : _controller = controller,
       _makeWatcher = watcher,
       _conditions = conditions ?? ComputerConditions.instance,
       _connectionChanges = connectionChanges ?? ConnectionController.instance,
       _connectionMode =
           connectionMode ?? (() => ConnectionController.instance.mode),
       _accountChanges =
           accountChanges ??
           Listenable.merge([
             AppSettings.instance.activeHostNotifier,
             AppSettings.instance.sessionTokenNotifier,
           ]),
       _now = now;

  /// The app's one scheduler.
  static final ComputerBackupScheduler instance = ComputerBackupScheduler(
    controller: ComputerBackupController.instance,
  );

  final ComputerBackupController _controller;
  final ComputerFolderWatcher Function() _makeWatcher;
  late final ComputerFolderWatcher _watcher = _makeWatcher();
  final ComputerConditions _conditions;
  final Listenable _connectionChanges;
  final ConnectionMode? Function() _connectionMode;
  final Listenable _accountChanges;
  final DateTime Function() _now;

  bool _started = false;
  ConnectionMode? _lastMode;

  /// The account and the folders being watched.
  String? _watchedFor;
  List<String> _watched = const [];
  int _timesChosenAgain = 0;
  bool _isWatchLimited = false;

  /// When every folder is read next. Null while there is none to read.
  DateTime? _scanAt;

  /// The files that changed, and when each may be sent.
  final Map<String, DateTime> _changed = {};

  /// Nothing runs before this, after a run that could not go on.
  DateTime? _notBefore;
  Timer? _timer;
  bool _running = false;

  /// Backs up now, and by itself from then on. Does nothing where folder
  /// backup is not offered.
  void start() {
    if (_started || !_controller.isSupported) return;
    _started = true;
    _lastMode = _connectionMode();
    _accountChanges.addListener(_onAccountChanged);
    _controller.addListener(_onController);
    _connectionChanges.addListener(_onConnectionChanged);
    _conditions.addListener(_tryAgain);
    _conditions.wakes.addListener(_scanSoon);
    _onAccountChanged();
  }

  /// Stops running anything by itself.
  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    _accountChanges.removeListener(_onAccountChanged);
    _controller.removeListener(_onController);
    _connectionChanges.removeListener(_onConnectionChanged);
    _conditions.removeListener(_tryAgain);
    _conditions.wakes.removeListener(_scanSoon);
    _timer?.cancel();
    await _watcher.stop();
  }

  void _onAccountChanged() {
    unawaited(() async {
      try {
        await _controller.load();
      } catch (e) {
        AppLog.instance.error('Folder backup could not start', e);
      }
      _onController();
    }());
  }

  void _onConnectionChanged() {
    final mode = _connectionMode();
    if (mode == _lastMode) return;
    _lastMode = mode;
    if (mode != null && mode != ConnectionMode.offline) _tryAgain();
  }

  /// What a run was waiting for may be over.
  void _tryAgain() {
    _notBefore = null;
    _plan();
  }

  void _scanSoon() {
    if (_scanAt == null) return;
    _scanAt = _now();
    _tryAgain();
  }

  /// The controller changed: its folders may have, or a run ended.
  void _onController() {
    if (!_started) return;
    final settings = _controller.settings;
    final folders = !settings.enabled
        ? <String>[]
        : [
            for (final folder in settings.folders)
              if (folder.confirmed) folder.path,
          ];
    folders.sort();
    if (_controller.accountKey != _watchedFor ||
        _controller.timesChosenAgain != _timesChosenAgain ||
        !listEquals(folders, _watched)) {
      _timesChosenAgain = _controller.timesChosenAgain;
      _watchedFor = _controller.accountKey;
      _watched = folders;
      unawaited(_watch(folders));
    } else {
      _plan();
    }
  }

  Future<void> _watch(List<String> folders) async {
    _changed.clear();
    _scanAt = null;
    _notBefore = null;
    _isWatchLimited = false;
    _timer?.cancel();
    if (folders.isEmpty) return _watcher.stop();
    try {
      await _watcher.watch(folders, onChanged: _onChanged, onLimit: _onLimit);
    } catch (e) {
      AppLog.instance.error('Folder backup could not watch the folders', e);
      _isWatchLimited = true;
    }
    if (!_started || !identical(folders, _watched)) return;
    // After the watches are set, so that no change falls in between.
    _scanAt = _now();
    _plan();
  }

  void _onLimit() {
    _isWatchLimited = true;
    AppLog.instance.info(
      'Folder backup reached the system limit on watched folders, so it reads '
      'every folder each '
      '${ComputerBackupConfig.unwatchedScanInterval.inMinutes} minutes instead',
    );
    if (_scanAt == null) return;
    _scanAt = _now();
    _plan();
  }

  void _onChanged(Set<String> paths) {
    final due = _now().add(ComputerBackupConfig.quietTime);
    for (final path in paths) {
      _changed[path] = due;
    }
    _plan();
  }

  /// Sets the timer for the next thing to do.
  void _plan() {
    _timer?.cancel();
    final scanAt = _scanAt;
    // A run that ends plans the next.
    if (!_started || scanAt == null || _running || _controller.isRunning) {
      return;
    }
    _controller.waiting.forEach((path, at) => _changed[path] ??= at);
    var next = scanAt;
    if (_changed.length > ComputerBackupConfig.maxQueuedChanges) {
      final soon = _now().add(ComputerBackupConfig.quietTime);
      if (soon.isBefore(scanAt)) next = _scanAt = soon;
      _changed.clear();
    }
    for (final due in _changed.values) {
      if (due.isBefore(next)) next = due;
    }
    if (_notBefore case final wait? when wait.isAfter(next)) next = wait;
    final delay = next.difference(_now());
    _timer = Timer(delay.isNegative ? Duration.zero : delay, _go);
  }

  Future<void> _go() async {
    if (_running) return;
    _running = true;
    try {
      await _runDue();
    } finally {
      _running = false;
    }
    _plan();
  }

  Future<void> _runDue() async {
    final startedAt = _now();
    final isScan = !_scanAt!.isAfter(startedAt);
    final due = {
      for (final MapEntry(key: path, value: at) in _changed.entries)
        if (!at.isAfter(startedAt)) path,
    };
    if (!isScan && due.isEmpty) return;
    final queued = Map.of(_changed);
    final folders = _watched;
    final end = await _controller.runAutomatic(changed: isScan ? null : due);
    if (!identical(folders, _watched)) return;
    if (end != ComputerBackupPhase.finished) {
      // Someone else's run, which plans the next when it ends.
      if (end == null && _controller.isRunning) return;
      // Everything stays due.
      _notBefore = _now().add(ComputerBackupConfig.retryInterval);
      return;
    }
    // A change that came in during the run waits its own turn.
    _changed.removeWhere(
      (path, at) => at == queued[path] && (isScan || due.contains(path)),
    );
    if (isScan) {
      _scanAt = _now().add(
        _isWatchLimited
            ? ComputerBackupConfig.unwatchedScanInterval
            : ComputerBackupConfig.scanInterval,
      );
    }
  }
}
