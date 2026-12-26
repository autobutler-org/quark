import 'dart:convert';

import 'package:quark/models/phone_backup.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether an account was offered phone backup on this phone, and whether it
/// dismissed the card in Photos for good (#5571).
typedef PhoneBackupOfferRecord = ({bool offered, bool dismissed});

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

  static String _offeredKey(String accountKey) =>
      'phoneBackup.offered.$accountKey';

  static String _dismissedKey(String accountKey) =>
      'phoneBackup.cardDismissed.$accountKey';

  /// How [accountKey] answered the offer to turn backup on (#5571).
  static Future<PhoneBackupOfferRecord> loadOffer(String accountKey) async {
    final prefs = await SharedPreferences.getInstance();
    return (
      offered: prefs.getBool(_offeredKey(accountKey)) ?? false,
      dismissed: prefs.getBool(_dismissedKey(accountKey)) ?? false,
    );
  }

  /// Remembers for good that [accountKey] was [offered] backup, or that it
  /// [dismissed] the card. What is false is left as it was.
  static Future<void> saveOffer(
    String accountKey, {
    bool offered = false,
    bool dismissed = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (offered) await prefs.setBool(_offeredKey(accountKey), true);
    if (dismissed) await prefs.setBool(_dismissedKey(accountKey), true);
  }

  /// The store of upload sessions a run of [accountKey]'s backup left open,
  /// so the next run resumes them.
  static Future<UploadSessionStore> openSessions(String accountKey) async =>
      PrefsUploadSessionStore(
        await SharedPreferences.getInstance(),
        'phoneBackup.sessions.$accountKey',
      );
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
