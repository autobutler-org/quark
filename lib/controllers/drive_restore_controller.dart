import 'package:flutter/foundation.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/services/drive_restore_service.dart';
import 'package:quark/utils/drive_restore_key.dart';
import 'package:quark/utils/error_text.dart';

/// Where the restore wizard is.
enum DriveRestoreStep {
  /// Asking for the Backup Key.
  key,

  /// Showing what the backup holds and asking to confirm.
  confirm,

  /// The Quark is restoring; nothing can be done but wait.
  restoring,

  /// The accounts are back and the files are being copied.
  restored,
}

/// Restores a Quark with no account from a backup drive (#5393).
///
/// [loadDrives] finds the drives; [choose] picks one. [checkKey] asks the
/// Quark whether the typed Backup Key opens it and moves to
/// [DriveRestoreStep.confirm] with the [summary]; [restore] commits. The key
/// is held only until [restore] succeeds or [reset] is called.
///
/// [error] is the thrown object from the last request, for
/// `Errors.driveRestore`.
class DriveRestoreController extends ChangeNotifier {
  /// Builds a controller. The functions default to [DriveRestoreService]'s.
  DriveRestoreController({
    Future<List<DriveRestoreDrive>> Function()? listDrives,
    Future<DriveRestoreSummary> Function({
      required String serial,
      required String backupKey,
      String? run,
    })?
    inspect,
    Future<DriveRestoreSummary> Function({
      required String serial,
      required String backupKey,
      required bool missingToBuiltIn,
      String? run,
    })?
    restore,
  }) : _listDrives = listDrives ?? DriveRestoreService.listDrives,
       _inspect = inspect ?? DriveRestoreService.inspect,
       _restore = restore ?? DriveRestoreService.restore;

  final Future<List<DriveRestoreDrive>> Function() _listDrives;
  final Future<DriveRestoreSummary> Function({
    required String serial,
    required String backupKey,
    String? run,
  })
  _inspect;
  final Future<DriveRestoreSummary> Function({
    required String serial,
    required String backupKey,
    required bool missingToBuiltIn,
    String? run,
  })
  _restore;

  List<DriveRestoreDrive> _drives = const [];
  bool _drivesLoaded = false;
  String? _serial;
  String _typedKey = '';
  String? _run;
  DriveRestoreStep _step = DriveRestoreStep.key;
  DriveRestoreSummary? _summary;
  bool _missingToBuiltIn = true;
  bool _busy = false;
  Object? _error;
  bool _disposed = false;

  /// The backup drives plugged in, as the last [loadDrives] found them.
  List<DriveRestoreDrive> get drives => _drives;

  /// Whether [loadDrives] has answered at least once.
  bool get drivesLoaded => _drivesLoaded;

  /// The drive being restored from: the one [choose] picked while it is
  /// still plugged in, otherwise the first drive that can restore.
  DriveRestoreDrive? get drive {
    for (final drive in _drives) {
      if (drive.serial == _serial) return drive;
    }
    for (final drive in _drives) {
      if (drive.kind == DriveRestoreDriveKind.restorable) return drive;
    }
    return null;
  }

  /// Where the wizard is.
  DriveRestoreStep get step => _step;

  /// What the Backup Key typed so far holds.
  DriveRestoreKey get key => DriveRestoreKey(_typedKey);

  /// What the backup would bring back, from [DriveRestoreStep.confirm] on.
  DriveRestoreSummary? get summary => _summary;

  /// Whether the files of a drive that is not plugged in go to built-in
  /// storage. Otherwise they stay on the backup drive.
  bool get missingToBuiltIn => _missingToBuiltIn;

  /// Whether a request is in flight.
  bool get busy => _busy;

  /// The thrown object from the last refused request, or null.
  Object? get error => _error;

  /// The names of the earlier backups to offer after the newest could not
  /// be read.
  List<String> get earlierRuns => switch (_error) {
    DriveRestoreRefusedException(:final earlierRuns) => earlierRuns,
    _ => const [],
  };

  /// Asks the Quark which backup drives are plugged in. A failure keeps the
  /// last list: this is polled, and a dropped request is not news.
  Future<void> loadDrives() async {
    try {
      _drives = await _listDrives();
      _drivesLoaded = true;
    } catch (e) {
      debugPrint('[drive_restore_controller.dart] list failed: $e');
      if (e is DriveRestoreRefusedException) {
        // The Quark has an account now: there is nothing to offer.
        _drives = const [];
        _drivesLoaded = true;
      }
    }
    _notify();
  }

  /// Picks the drive to restore from.
  void choose(String serial) {
    _serial = serial;
    _notify();
  }

  /// Records the Backup Key as typed and clears the last refusal.
  void typeKey(String typed) {
    _typedKey = typed;
    _error = null;
    _notify();
  }

  /// Sets where the files of a missing drive go.
  void setMissingToBuiltIn(bool value) {
    _missingToBuiltIn = value;
    _notify();
  }

  /// Asks the Quark whether the typed key opens the drive. [run] picks an
  /// earlier backup after the newest could not be read.
  Future<void> checkKey({String? run}) async {
    final serial = drive?.serial;
    if (_busy || serial == null || !key.isComplete) return;
    _busy = true;
    _error = null;
    _notify();
    try {
      _summary = await _inspect(
        serial: serial,
        backupKey: key.normalized,
        run: run,
      );
      _serial = serial;
      _run = run;
      _step = DriveRestoreStep.confirm;
    } catch (e) {
      debugPrint('[drive_restore_controller.dart] check failed: $e');
      _error = e;
    }
    _busy = false;
    _notify();
  }

  /// Goes back from the confirmation to the Backup Key.
  void back() {
    if (_busy || _step != DriveRestoreStep.confirm) return;
    _step = DriveRestoreStep.key;
    _summary = null;
    _error = null;
    _notify();
  }

  /// Restores the Quark. On success the step is
  /// [DriveRestoreStep.restored] and the key is forgotten; a refusal returns
  /// to the confirmation with [error] set.
  Future<void> restore() async {
    final serial = _serial;
    if (_busy || serial == null || _step != DriveRestoreStep.confirm) return;
    _busy = true;
    _error = null;
    _step = DriveRestoreStep.restoring;
    _notify();
    try {
      _summary = await _restore(
        serial: serial,
        backupKey: key.normalized,
        missingToBuiltIn: _missingToBuiltIn,
        run: _run,
      );
      _typedKey = '';
      _step = DriveRestoreStep.restored;
    } catch (e) {
      debugPrint('[drive_restore_controller.dart] restore failed: $e');
      _error = e;
      _step = DriveRestoreStep.confirm;
    }
    _busy = false;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
