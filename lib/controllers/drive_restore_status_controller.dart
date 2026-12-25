import 'package:flutter/foundation.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/services/drive_restore_service.dart';
import 'package:quark/services/jobs_service.dart';

/// What a restored Quark shows about the restore it came back from, and the
/// Backup Key an admin can read back (#5393).
///
/// [load] asks how the copy of the files is going, [retry] carries on a copy
/// that stopped, and [dismiss] puts a finished one away. [revealKey] reads the Backup Key with the admin's password into
/// [keyWords], and [forgetKey] drops it again: the words are never kept
/// longer than the dialog showing them.
class DriveRestoreStatusController extends ChangeNotifier {
  /// Builds a controller. The functions default to [DriveRestoreService]'s.
  DriveRestoreStatusController({
    Future<DriveRestoreStatus> Function()? status,
    Future<void> Function()? dismiss,
    Future<void> Function(int id)? retryJob,
    Future<List<String>> Function({required String password})? backupKey,
  }) : _status = status ?? DriveRestoreService.status,
       _dismiss = dismiss ?? DriveRestoreService.dismiss,
       _retryJob = retryJob ?? JobsService.retryJob,
       _backupKey = backupKey ?? DriveRestoreService.backupKey;

  final Future<DriveRestoreStatus> Function() _status;
  final Future<void> Function() _dismiss;
  final Future<void> Function(int id) _retryJob;
  final Future<List<String>> Function({required String password}) _backupKey;

  DriveRestoreStatus? _restore;
  Object? _error;
  List<String>? _keyWords;
  Object? _keyError;
  bool _revealing = false;
  bool _disposed = false;

  /// The restore, or null when this Quark did not come back from one, the
  /// restore was dismissed, or nothing has loaded.
  DriveRestoreStatus? get restore =>
      _restore?.restored == true ? _restore : null;

  /// The thrown object from the last failed [dismiss] or [retry].
  Object? get error => _error;

  /// The Backup Key's words while they are on screen.
  List<String>? get keyWords => _keyWords;

  /// The thrown object from the last failed [revealKey].
  Object? get keyError => _keyError;

  /// Whether [revealKey] is asking the Quark.
  bool get revealing => _revealing;

  /// Whether [load] is worth repeating: files are still being copied.
  bool get copying => restore?.phase == DriveRestorePhase.copying;

  /// Reads the restore's state. A failure keeps what was known.
  Future<void> load() async {
    try {
      _restore = await _status();
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] load failed: $e');
    }
    _notify();
  }

  /// Puts a finished restore away.
  Future<void> dismiss() async {
    try {
      await _dismiss();
      _restore = null;
      _error = null;
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] dismiss failed: $e');
      _error = e;
    }
    _notify();
  }

  /// Carries on a copy that was interrupted, then reads its state again.
  Future<void> retry() async {
    final id = int.tryParse(restore?.jobId ?? '');
    if (id == null) return;
    try {
      await _retryJob(id);
      _error = null;
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] retry failed: $e');
      _error = e;
      _notify();
      return;
    }
    await load();
  }

  /// Reads the Backup Key with the admin's login [password].
  Future<void> revealKey(String password) async {
    if (_revealing) return;
    _revealing = true;
    _keyError = null;
    _notify();
    try {
      _keyWords = await _backupKey(password: password);
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] reveal failed: $e');
      _keyError = e;
    }
    _revealing = false;
    _notify();
  }

  /// Drops the Backup Key and the last reveal's error.
  void forgetKey() {
    _keyWords = null;
    _keyError = null;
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
