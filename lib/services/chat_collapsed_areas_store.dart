import 'dart:convert';

import 'package:quark/services/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Key-value adapter backing [ChatCollapsedAreasStore] so widget and unit tests
/// run cleanly without initializing platform channels.
abstract interface class ChatCollapsedAreasKeyValue {
  /// Reads the JSON string stored at [key], or null.
  String? getString(String key);

  /// Stores [value] under [key].
  Future<void> setString(String key, String value);

  /// Removes [key].
  Future<void> remove(String key);

  /// Lists every stored key.
  Set<String> getKeys();
}

SharedPreferences? _defaultLoadedPrefs() => AppSettings.instance.loadedPrefs;

/// Default `SharedPreferences` adapter backed by [AppSettings.loadedPrefs],
/// falling back to in-memory storage when preferences have not been loaded in
/// unit or widget tests so `SharedPreferences.getInstance()` is never touched.
class SharedPreferencesCollapsedAreasKeyValue
    implements ChatCollapsedAreasKeyValue {
  /// Creates the adapter reading [prefs] (defaulting to
  /// [AppSettings.loadedPrefs]).
  const SharedPreferencesCollapsedAreasKeyValue([
    this._prefs = _defaultLoadedPrefs,
  ]);

  static final Map<String, String> _unloadedFallback = {};

  final SharedPreferences? Function() _prefs;

  /// Clears the in-memory fallback map between test cases.
  static void clearFallback() => _unloadedFallback.clear();

  @override
  String? getString(String key) {
    final prefs = _prefs();
    return prefs != null ? prefs.getString(key) : _unloadedFallback[key];
  }

  @override
  Future<void> setString(String key, String value) async {
    final prefs = _prefs();
    if (prefs != null) {
      await prefs.setString(key, value);
    } else {
      _unloadedFallback[key] = value;
    }
  }

  @override
  Future<void> remove(String key) async {
    final prefs = _prefs();
    if (prefs != null) {
      await prefs.remove(key);
    } else {
      _unloadedFallback.remove(key);
    }
  }

  @override
  Set<String> getKeys() {
    final prefs = _prefs();
    return prefs != null ? prefs.getKeys() : _unloadedFallback.keys.toSet();
  }
}

/// In-memory [ChatCollapsedAreasKeyValue] for deterministic unit tests.
class MemoryCollapsedAreasKeyValue implements ChatCollapsedAreasKeyValue {
  /// Raw key-value map exposed for inspection in tests.
  final Map<String, String> entries = {};

  @override
  String? getString(String key) => entries[key];

  @override
  Future<void> setString(String key, String value) async {
    entries[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    entries.remove(key);
  }

  @override
  Set<String> getKeys() => entries.keys.toSet();
}

/// Local per-`(normalizedHost, accountId)` store for which household chat
/// channel areas the signed-in reader has collapsed (#3560, #5536).
///
/// Uses [AppSettings.loadedPrefs] without calling
/// `SharedPreferences.getInstance()` directly when preferences are unloaded,
/// and wipes entries cleanly on sign-out ([forget]) or host removal
/// ([forgetHost]).
class ChatCollapsedAreasStore {
  /// Creates a collapsed-areas store backed by [storage].
  const ChatCollapsedAreasStore({
    ChatCollapsedAreasKeyValue storage =
        const SharedPreferencesCollapsedAreasKeyValue(),
  }) : _storage = storage;

  /// Shared default store instance.
  static const ChatCollapsedAreasStore instance = ChatCollapsedAreasStore();

  static const String _prefix = 'chat_collapsed_areas_v1:';
  static const int _formatVersion = 1;

  final ChatCollapsedAreasKeyValue _storage;

  /// Clears the unloaded in-memory fallback between widget tests.
  static void clearMemoryFallback() =>
      SharedPreferencesCollapsedAreasKeyValue.clearFallback();

  /// Canonical lowercase host key with trailing slashes stripped (preserving
  /// `/` for same-origin web sessions).
  static String normalizeHost(String host) {
    var clean = host.trim().toLowerCase();
    if (clean == '/') return '/';
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    return clean;
  }

  /// Storage key for [accountId] on [host].
  static String storageKey(String host, int accountId) =>
      '$_prefix${normalizeHost(host)}:$accountId';

  /// Key prefix matching every account's collapsed areas stored for [host].
  static String hostPrefix(String host) => '$_prefix${normalizeHost(host)}:';

  /// Reads collapsed area IDs synchronously for `([host], [accountId])`.
  Set<int> readSync(String host, int accountId) {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty || accountId <= 0) return const {};
    final raw = _storage.getString(storageKey(normalized, accountId));
    if (raw == null || raw.isEmpty) return const {};
    return _decodeAreaIds(raw);
  }

  /// Persists [collapsedAreaIds] for `([host], [accountId])`, removing the key
  /// when empty.
  Future<void> write(
    String host,
    int accountId,
    Set<int> collapsedAreaIds,
  ) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty || accountId <= 0) return;
    final key = storageKey(normalized, accountId);
    final sorted = collapsedAreaIds.where((id) => id > 0).toList()..sort();
    if (sorted.isEmpty) {
      await _storage.remove(key);
      return;
    }
    await _storage.setString(
      key,
      jsonEncode({'version': _formatVersion, 'areaIds': sorted}),
    );
  }

  /// Deletes stored collapsed areas for `([host], [accountId])` on sign-out.
  Future<void> forget(String host, int accountId) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty || accountId <= 0) return;
    await _storage.remove(storageKey(normalized, accountId));
  }

  /// Deletes stored collapsed areas across all accounts for [host].
  Future<void> forgetHost(String host) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty) return;
    final prefix = hostPrefix(normalized);
    for (final key in _storage.getKeys()) {
      if (key.startsWith(prefix)) {
        await _storage.remove(key);
      }
    }
  }

  static Set<int> _decodeAreaIds(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != _formatVersion ||
          decoded['areaIds'] is! List) {
        return const {};
      }
      return {
        for (final item in decoded['areaIds'] as List)
          if (item is num && item.toInt() > 0) item.toInt(),
      };
    } on Object {
      return const {};
    }
  }
}
