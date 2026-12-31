import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/offsite_backup_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The off-site copy the Storage tab shows (#5387): reading its status,
/// setting it up, starting a copy, turning it off, and reading it again when
/// a backup starts, ends or is rescheduled anywhere.
///
/// Service calls arrive as function parameters defaulting to
/// [OffsiteBackupService]'s, so a test passes fakes without a mocking
/// library.
class OffsiteBackupController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller. [events] defaults to the app's event stream.
  OffsiteBackupController({
    Future<OffsiteBackupStatus> Function() get = OffsiteBackupService.getStatus,
    Future<OffsiteBackupStatus> Function(
          OffsiteBackupSettings settings, {
          required String password,
        })
        save =
        OffsiteBackupService.save,
    Future<void> Function({required String password}) remove =
        OffsiteBackupService.remove,
    Future<void> Function() backUpNow = OffsiteBackupService.backUpNow,
    Stream<FileEvent>? events,
  }) : _get = get,
       _save = save,
       _remove = remove,
       _backUpNow = backUpNow {
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  static const _reloadOn = {
    'backup_started',
    'backup_completed',
    'backup_failed',
    'backup_schedule_changed',
    'resync',
  };

  final Future<OffsiteBackupStatus> Function() _get;
  final Future<OffsiteBackupStatus> Function(
    OffsiteBackupSettings settings, {
    required String password,
  })
  _save;
  final Future<void> Function({required String password}) _remove;
  final Future<void> Function() _backUpNow;
  late final StreamSubscription<FileEvent> _events;

  OffsiteBackupStatus? _status;
  Object? _error;
  bool _isLoading = false;
  bool _isWorking = false;

  /// The newest status read, or null before the first answer.
  OffsiteBackupStatus? get status => _status;

  /// What the last read or action threw, or null when it went well.
  Object? get error => _error;

  /// Whether the first read is still in flight.
  bool get isLoading => _isLoading && _status == null;

  /// Whether [backUpNow] is in flight.
  bool get isWorking => _isWorking;

  /// Reads the status. A failed read keeps the last status and sets [error].
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      _status = await _get();
      _error = null;
    } catch (error) {
      debugPrint('[offsite_backup_controller.dart] load: $error');
      _error = error;
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Sets up or changes the off-site copy. Throws what the Quark refused
  /// with, for the setup dialog to show beside the form.
  Future<void> save(
    OffsiteBackupSettings settings, {
    required String password,
  }) async {
    _status = await _save(settings, password: password);
    _error = null;
    notifyListeners();
  }

  /// Turns the off-site copy off. Throws what the Quark refused with, for the
  /// confirmation to show under the password.
  Future<void> turnOff({required String password}) async {
    await _remove(password: password);
    await load();
  }

  /// Starts a copy now. A refusal sets [error].
  Future<void> backUpNow() async {
    if (_isWorking) return;
    _isWorking = true;
    _error = null;
    notifyListeners();
    try {
      await _backUpNow();
      _status = await _get();
    } catch (error) {
      debugPrint('[offsite_backup_controller.dart] backUpNow: $error');
      _error = error;
    }
    _isWorking = false;
    notifyListeners();
  }

  void _onEvent(FileEvent event) {
    if (_reloadOn.contains(event.kind)) load();
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }
}
