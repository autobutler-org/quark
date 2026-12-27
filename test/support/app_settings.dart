import 'dart:convert';

import 'package:quark/services/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_storage.dart';

/// Configures [AppSettings.instance] with mock preferences and optional host,
/// session, username, and secure storage state, then loads it.
///
/// Pass `mockStorage: false` when the enclosing group already installed a
/// custom secure storage mock (for example via `setUpAll`).
Future<AppSettings> useTestAppSettings({
  List<HostEntry> hosts = const [],
  int activeHostIndex = 0,
  String? sessionToken,
  String? username,
  Map<String, Object> preferences = const {},
  Map<String, String>? secureStorage,
  Object? secureStorageError,
  bool mockStorage = true,
}) async {
  if (mockStorage) {
    mockSecureStorage(
      secureStorage ?? (sessionToken != null ? <String, String>{} : null),
      secureStorageError,
    );
  }
  SharedPreferences.setMockInitialValues({
    if (hosts.isNotEmpty) ...{
      'hosts': jsonEncode([for (final h in hosts) h.toJson()]),
      'activeHostIndex': activeHostIndex,
    },
    ...preferences,
  });
  final settings = AppSettings.instance;
  await settings.load();
  if (sessionToken != null) await settings.setSessionToken(sessionToken);
  if (username != null) await settings.setUsername(username);
  return settings;
}
