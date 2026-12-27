import 'package:flutter/foundation.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/services/backup_device_identity.dart';
import 'package:quark/services/computer_backup_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Lists the account's other computers and how the folder backup of each is
/// doing (#5579), and takes one off the list.
class ComputerBackupStatusController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real service unless a test passes
  /// fakes.
  ComputerBackupStatusController({
    Future<List<ComputerBackup>> Function() list = ComputerBackupService.list,
    Future<void> Function(String id) remove = ComputerBackupService.remove,
    Future<String> Function() deviceId = BackupDeviceIdentity.id,
  }) : _list = list,
       _remove = remove,
       _deviceId = deviceId;

  final Future<List<ComputerBackup>> Function() _list;
  final Future<void> Function(String id) _remove;
  final Future<String> Function() _deviceId;

  List<ComputerBackup> _computers = const [];
  Object? _error;
  String _errorAction = '';
  String? _forgettingId;

  /// The account's computers, without the one this app runs on. That one says
  /// more about itself.
  List<ComputerBackup> get computers => _computers;

  /// Whether there is nothing to show: no computer, and nothing went wrong.
  bool get isEmpty => _computers.isEmpty && _error == null;

  /// What went wrong last, worded by `Errors.message` with [errorAction].
  Object? get error => _error;

  /// What [error] kept from happening.
  String get errorAction => _errorAction;

  /// The computer being taken off the list, null when none is.
  String? get forgettingId => _forgettingId;

  /// Reads the list. Keeps what it had when that fails.
  Future<void> load() async {
    try {
      final computers = await _list();
      final own = await _deviceId();
      _computers = [
        for (final computer in computers)
          if (computer.id != own) computer,
      ];
      _error = null;
    } on ApiException catch (e) {
      // A Quark from before this has no computers to list.
      _fail(e.statusCode == 404 ? null : e, 'load your computers');
    } catch (e) {
      _fail(e, 'load your computers');
    }
    notifyListeners();
  }

  /// Takes the computer [id] off the list. Its files stay on the Quark.
  Future<void> forget(String id) async {
    if (_forgettingId != null) return;
    _forgettingId = id;
    notifyListeners();
    try {
      await _remove(id);
      _drop(id);
    } on ApiException catch (e) {
      // Already gone, as when another device removed it.
      e.statusCode == 404 ? _drop(id) : _fail(e, 'remove the computer');
    } catch (e) {
      _fail(e, 'remove the computer');
    }
    _forgettingId = null;
    notifyListeners();
  }

  /// Drops everything, as after signing out.
  void clear() {
    _computers = const [];
    _error = null;
    notifyListeners();
  }

  void _drop(String id) {
    _error = null;
    _computers = [
      for (final computer in _computers)
        if (computer.id != id) computer,
    ];
  }

  void _fail(Object? error, String action) {
    _error = error;
    _errorAction = action;
  }
}
