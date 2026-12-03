import 'dart:convert';

import 'package:quark/models/phone_backup.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where phone backup keeps its settings on the phone (#4162), one slot per
/// Quark and account, named by an account key.
abstract final class PhoneBackupPrefs {
  static String _settingsKey(String accountKey) =>
      'phoneBackup.settings.$accountKey';

  /// The settings stored for [accountKey], the defaults when there are none.
  static Future<PhoneBackupSettings> loadSettings(String accountKey) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final decoded = jsonDecode(
        prefs.getString(_settingsKey(accountKey)) ?? '',
      );
      if (decoded is Map<String, dynamic>) {
        return PhoneBackupSettings.fromJson(decoded);
      }
    } on FormatException {
      // Nothing stored, or nothing this build can read.
    }
    return const PhoneBackupSettings();
  }

  /// Stores [settings] for [accountKey].
  static Future<void> saveSettings(
    String accountKey,
    PhoneBackupSettings settings,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _settingsKey(accountKey),
      jsonEncode(settings.toJson()),
    );
  }

  /// The store of upload sessions a run of [accountKey]'s backup left open,
  /// so the next run resumes them. Read from disk, not the cache, since a
  /// run in the other engine (#4165) may have written them.
  static Future<UploadSessionStore> openSessions(String accountKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return PrefsUploadSessionStore(prefs, 'phoneBackup.sessions.$accountKey');
  }
}

/// Upload session records kept in [SharedPreferences] under one key, so a
/// backup the app was closed in the middle of resumes on the next launch.
///
/// The upload manager's native store is in memory because the user is
/// watching that upload; a backup runs unattended and is cut off whenever
/// the app leaves the screen.
class PrefsUploadSessionStore implements UploadSessionStore {
  /// Reads the records stored in [_prefs] under [_key].
  PrefsUploadSessionStore(this._prefs, this._key) {
    try {
      final decoded = jsonDecode(_prefs.getString(_key) ?? '');
      if (decoded is! List) return;
      for (final encoded in decoded) {
        final record = UploadSessionRecord.decode(
          encoded is String ? encoded : null,
        );
        if (record != null) _records[record.fileKey] = record;
      }
    } on FormatException {
      // Nothing stored, or nothing this build can read.
    }
  }

  final SharedPreferences _prefs;
  final String _key;
  final Map<String, UploadSessionRecord> _records = {};

  @override
  UploadSessionRecord? read(String fileKey) => _records[fileKey];

  @override
  void write(UploadSessionRecord record) {
    _records[record.fileKey] = record;
    _save();
  }

  @override
  void remove(String fileKey) {
    if (_records.remove(fileKey) != null) _save();
  }

  @override
  void pruneStale({
    DateTime? now,
    Duration ttl = UploadConfig.sessionRecordTtl,
  }) {
    final before = _records.length;
    _records.removeWhere((_, record) => record.isStale(now: now, ttl: ttl));
    if (_records.length != before) _save();
  }

  void _save() {
    // Best effort and not awaited: a record that did not reach the disk
    // costs one upload its resume, never its correctness.
    _prefs.setString(
      _key,
      jsonEncode([for (final record in _records.values) record.encode()]),
    );
  }
}
