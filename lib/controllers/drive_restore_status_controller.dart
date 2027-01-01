import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/services/drive_restore_service.dart';
import 'package:quark/services/jobs_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/offsite_backup_key.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What a restored Quark shows about the restore it came back from, its
/// post-restore checklist, and the Backup Key an admin can read back and
/// confirm (#5393, #6086).
///
/// [load] asks how the copy of the files is going, [retry] carries on a copy
/// that stopped, [toggleStep] checks or unchecks a post-restore checklist item,
/// [dismiss] puts a finished banner away, and [reopen] brings it back while
/// items remain undone. [revealKey] reads the Backup Key with the admin's
/// password into [keyWords], [startConfirmingKey] moves to the sampled-word
/// check using [pickOffsiteBackupKeyChecks], [confirmKeyWords] checks what
/// was typed with [firstWrongOffsiteBackupKeyWord] and records confirmation
/// on the Quark, and [forgetKey] drops the words again: the words are never
/// kept longer than the dialog showing them.
class DriveRestoreStatusController extends ChangeNotifier {
  /// Builds a controller. The functions default to [DriveRestoreService]'s.
  DriveRestoreStatusController({
    Future<DriveRestoreStatus> Function()? status,
    FutureOr<DriveRestoreStatus?> Function()? dismiss,
    Future<DriveRestoreStatus> Function()? reopen,
    Future<DriveRestoreStatus> Function({
      required String item,
      required bool done,
    })?
    setChecklistItem,
    Future<void> Function(int id)? retryJob,
    Future<List<String>> Function({required String password})? backupKey,
    Future<void> Function()? confirmBackupKey,
    List<int> Function(int length)? pickCheckIndexes,
  }) : _status = status ?? DriveRestoreService.status,
       _dismiss = dismiss ?? DriveRestoreService.dismiss,
       _reopen = reopen ?? DriveRestoreService.reopen,
       _setChecklistItem =
           setChecklistItem ?? DriveRestoreService.setChecklistItem,
       _retryJob = retryJob ?? JobsService.retryJob,
       _backupKey = backupKey ?? DriveRestoreService.backupKey,
       _confirmBackupKey =
           confirmBackupKey ?? DriveRestoreService.confirmBackupKey,
       _pickCheckIndexes = pickCheckIndexes ?? pickOffsiteBackupKeyChecks;

  final Future<DriveRestoreStatus> Function() _status;
  final FutureOr<DriveRestoreStatus?> Function() _dismiss;
  final Future<DriveRestoreStatus> Function() _reopen;
  final Future<DriveRestoreStatus> Function({
    required String item,
    required bool done,
  })
  _setChecklistItem;
  final Future<void> Function(int id) _retryJob;
  final Future<List<String>> Function({required String password}) _backupKey;
  final Future<void> Function() _confirmBackupKey;
  final List<int> Function(int length) _pickCheckIndexes;

  DriveRestoreStatus? _restore;
  Object? _error;
  List<String>? _keyWords;
  Object? _keyError;
  bool _revealing = false;
  bool _confirmingKey = false;
  List<int> _checkIndexes = const [];
  String? _checkError;
  bool _savingConfirmation = false;
  bool _disposed = false;

  /// The restore, or null when this Quark did not come back from one, the
  /// restore was dismissed, or nothing has loaded.
  DriveRestoreStatus? get restore =>
      _restore?.restored == true ? _restore : null;

  /// Whether a finished restore's post-restore checklist was dismissed while
  /// items remain undone, so Settings → Storage can reopen it (#6086).
  bool get checklistDismissed =>
      _restore?.restored == false && _restore?.checklistDismissed == true;

  /// Post-restore checklist steps already ticked off (#6086).
  Set<DriveRestoreChecklistStep> get completedSteps => {
    for (final wire in _restore?.checklistDone ?? const <String>[])
      ?DriveRestoreChecklistStep.tryParse(wire),
  };

  /// How many post-restore checklist steps are still unchecked.
  int get remainingChecklistCount =>
      DriveRestoreChecklistStep.values.length - completedSteps.length;

  /// The thrown object from the last failed [dismiss], [reopen], [toggleStep],
  /// or [retry].
  Object? get error => _error;

  /// The Backup Key's words while they are on screen.
  List<String>? get keyWords => _keyWords;

  /// The thrown object from the last failed [revealKey].
  Object? get keyError => _keyError;

  /// Whether [revealKey] is asking the Quark.
  bool get revealing => _revealing;

  /// Whether the Backup Key dialog is on the sampled-word check step.
  bool get confirmingKey => _confirmingKey;

  /// Zero-based word positions sampled for the current confirmation check.
  List<int> get checkIndexes => _checkIndexes;

  /// User-facing error for the sampled-word check or saving confirmation.
  String? get checkError => _checkError;

  /// Whether [confirmKeyWords] is saving confirmation to the Quark.
  bool get savingConfirmation => _savingConfirmation;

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

  /// Puts a finished restore away. If checklist items remain undone, the
  /// Quark returns `checklistDismissed: true` so Storage can reopen it.
  Future<void> dismiss() async {
    try {
      final updated = await _dismiss();
      _restore = updated ?? const DriveRestoreStatus(restored: false);
      _error = null;
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] dismiss failed: $e');
      _error = e;
    }
    _notify();
  }

  /// Reopens a dismissed post-restore checklist while items remain undone.
  Future<void> reopen() async {
    try {
      _restore = await _reopen();
      _error = null;
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] reopen failed: $e');
      _error = e;
    }
    _notify();
  }

  /// Checks or unchecks [step] on the post-restore checklist (#6086).
  Future<void> toggleStep(DriveRestoreChecklistStep step) async {
    final nextDone = !completedSteps.contains(step);
    try {
      _restore = await _setChecklistItem(item: step.wire, done: nextDone);
      _error = null;
    } catch (e) {
      debugPrint(
        '[drive_restore_status_controller.dart] toggleStep failed: $e',
      );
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
      final words = await _backupKey(password: password);
      _keyWords = words;
      _checkIndexes = _pickCheckIndexes(words.length);
      _confirmingKey = false;
      _checkError = null;
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] reveal failed: $e');
      _keyError = e;
    }
    _revealing = false;
    _notify();
  }

  /// Moves the reveal dialog from showing the 16 words to asking back the
  /// sampled words.
  void startConfirmingKey() {
    final words = _keyWords;
    if (words == null || words.isEmpty) return;
    if (_checkIndexes.isEmpty) {
      _checkIndexes = _pickCheckIndexes(words.length);
    }
    _confirmingKey = true;
    _checkError = null;
    _notify();
  }

  /// Returns from the sampled-word check step back to showing the 16 words.
  void backToWords() {
    _confirmingKey = false;
    _checkError = null;
    _notify();
  }

  /// Checks [typed] against the sampled [checkIndexes] of [keyWords] using
  /// [firstWrongOffsiteBackupKeyWord]. When every sampled word matches,
  /// records confirmation on the Quark and returns true.
  Future<bool> confirmKeyWords(List<String> typed) async {
    final words = _keyWords;
    if (words == null || _savingConfirmation) return false;
    final wrong = firstWrongOffsiteBackupKeyWord(words, _checkIndexes, typed);
    if (wrong != null) {
      _checkError =
          'Word $wrong does not match. Check your paper and try again.';
      _notify();
      return false;
    }
    _savingConfirmation = true;
    _checkError = null;
    _notify();
    try {
      await _confirmBackupKey();
      _savingConfirmation = false;
      _notify();
      // Refresh restore state if this Quark was restored so the Backup Key
      // checklist step reflects its ticked state.
      if (_restore != null && (_restore!.restored || checklistDismissed)) {
        await load();
      }
      return true;
    } catch (e) {
      debugPrint('[drive_restore_status_controller.dart] confirm failed: $e');
      _savingConfirmation = false;
      _checkError = Errors.message(e, 'confirm the Backup Key');
      _notify();
      return false;
    }
  }

  /// Drops the Backup Key and resets the reveal / confirmation state.
  void forgetKey() {
    _keyWords = null;
    _keyError = null;
    _confirmingKey = false;
    _checkIndexes = const [];
    _checkError = null;
    _savingConfirmation = false;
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
