import 'dart:convert';

import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/phone_backup_prefs.dart'
    show PrefsUploadSessionStore;
import 'package:quark/utils/upload_session_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where folder backup keeps its settings on the computer (#5574), one slot
/// per Quark and account, named by an account key.
abstract final class ComputerBackupPrefs {
  static String _settingsKey(String accountKey) =>
      'computerBackup.settings.$accountKey';

  /// The settings stored for [accountKey], the defaults when there are none.
  static Future<ComputerBackupSettings> loadSettings(String accountKey) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final decoded = jsonDecode(
        prefs.getString(_settingsKey(accountKey)) ?? '',
      );
      if (decoded is Map<String, dynamic>) {
        return ComputerBackupSettings.fromJson(decoded);
      }
    } on FormatException {
      // Nothing stored, or nothing this build can read.
    }
    return const ComputerBackupSettings();
  }

  /// Stores [settings] for [accountKey].
  static Future<void> saveSettings(
    String accountKey,
    ComputerBackupSettings settings,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _settingsKey(accountKey),
      jsonEncode(settings.toJson()),
    );
  }

  /// The store of upload sessions a run of [accountKey]'s backup left open,
  /// so the next run carries on with them.
  static Future<UploadSessionStore> openSessions(String accountKey) async =>
      PrefsUploadSessionStore(
        await SharedPreferences.getInstance(),
        'computerBackup.sessions.$accountKey',
      );
}
