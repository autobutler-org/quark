import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';

/// A phone backup that is only a switch: turning it on works unless the phone
/// refuses its photos, and nothing is ever copied.
class FakePhoneBackup extends PhoneBackupController {
  /// Creates a backup that is off, on a phone that allows its photos.
  FakePhoneBackup() : super(isSupported: () => true, account: () => null);

  /// Whether this is a phone at all.
  bool supported = true;

  /// What [load] finds.
  PhoneBackupSettings stored = const PhoneBackupSettings();

  /// What the phone answers when asked for its photos.
  PhoneBackupAccess access = PhoneBackupAccess.full;

  PhoneBackupSettings _current = const PhoneBackupSettings();
  PhoneBackupAccess? _photoAccess;

  @override
  bool get isSupported => supported;

  @override
  PhoneBackupSettings get settings => _current;

  @override
  PhoneBackupAccess? get photoAccess => _photoAccess;

  @override
  Future<void> load() async => _current = stored;

  @override
  Future<void> setEnabled(
    bool enabled, {
    required PhoneBackupDevicePicker pick,
    PhoneBackupMobileDataAsker? askMobileData,
  }) async {
    _photoAccess = access;
    if (access != PhoneBackupAccess.denied) {
      _current = _current.copyWith(enabled: enabled);
    }
    notifyListeners();
  }
}
