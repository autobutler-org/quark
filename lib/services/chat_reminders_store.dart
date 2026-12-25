import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:quark/models/chat_message_reminder.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Key-value adapter backing [ChatRemindersStore] so pure-Dart tests run in
/// memory without initializing platform channels.
abstract interface class ChatRemindersKeyValue {
  /// Reads the string stored at [key], or null.
  Future<String?> getString(String key);

  /// Stores [value] under [key].
  Future<void> setString(String key, String value);

  /// Removes [key].
  Future<void> remove(String key);

  /// Lists every stored key.
  Future<Set<String>> getKeys();
}

/// Default `SharedPreferences` adapter, resolved lazily on first async call so
/// constructing [ChatRemindersStore] never touches a platform channel, and
/// degrading quietly when a widget test has not registered a mock
/// `SharedPreferences` plugin.
class SharedPreferencesRemindersKeyValue implements ChatRemindersKeyValue {
  /// Creates the lazy `SharedPreferences` adapter.
  const SharedPreferencesRemindersKeyValue();

  @override
  Future<String?> getString(String key) async {
    try {
      return (await SharedPreferences.getInstance()).getString(key);
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> setString(String key, String value) async {
    try {
      await (await SharedPreferences.getInstance()).setString(key, value);
    } on MissingPluginException {
      // Widget test without a mocked SharedPreferences channel.
    }
  }

  @override
  Future<void> remove(String key) async {
    try {
      await (await SharedPreferences.getInstance()).remove(key);
    } on MissingPluginException {
      // Widget test without a mocked SharedPreferences channel.
    }
  }

  @override
  Future<Set<String>> getKeys() async {
    try {
      return (await SharedPreferences.getInstance()).getKeys();
    } on MissingPluginException {
      return const <String>{};
    }
  }
}

/// In-memory [ChatRemindersKeyValue] for deterministic unit and widget tests.
class MemoryRemindersKeyValue implements ChatRemindersKeyValue {
  /// Raw key-value map exposed for inspection in tests.
  final Map<String, String> entries = {};

  @override
  Future<String?> getString(String key) async => entries[key];

  @override
  Future<void> setString(String key, String value) async {
    entries[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    entries.remove(key);
  }

  @override
  Future<Set<String>> getKeys() async => entries.keys.toSet();
}

/// Local per-`(normalizedHost, accountId)` store for on-device chat message
/// reminders (#5500).
///
/// Stores only `(id, channelId, messageId, rootId, remindAt, createdAt)` —
/// never message plaintext, author names, or channel names — and wipes entries
/// cleanly on sign-out ([forget]) or host removal ([forgetHost]).
class ChatRemindersStore {
  /// Creates a reminders store backed by [storage] (lazily defaulting to
  /// `SharedPreferences`).
  const ChatRemindersStore({
    ChatRemindersKeyValue storage = const SharedPreferencesRemindersKeyValue(),
  }) : _storage = storage;

  /// Shared default store instance.
  static const ChatRemindersStore instance = ChatRemindersStore();

  static const String _prefix = 'chat_message_reminders_v1:';
  static const int _formatVersion = 1;

  final ChatRemindersKeyValue _storage;

  /// Canonical lowercase host key with trailing slashes stripped.
  static String normalizeHost(String host) {
    var clean = host.trim().toLowerCase();
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    return clean;
  }

  /// Storage key for [accountId] on [host].
  static String storageKey(String host, int accountId) =>
      '$_prefix${normalizeHost(host)}:$accountId';

  /// Key prefix matching every account's reminders stored for [host].
  static String hostPrefix(String host) => '$_prefix${normalizeHost(host)}:';

  /// Loads stored reminders for `([host], [accountId])`, sorted by `remindAt`
  /// ascending. Malformed payloads are ignored cleanly.
  Future<List<ChatMessageReminder>> read(String host, int accountId) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty || accountId <= 0) return const [];
    final raw = await _storage.getString(storageKey(normalized, accountId));
    if (raw == null || raw.isEmpty) return const [];
    return _decodeReminders(raw);
  }

  /// Persists [reminders] for `([host], [accountId])`, removing the storage key
  /// entirely when [reminders] is empty.
  Future<void> write(
    String host,
    int accountId,
    List<ChatMessageReminder> reminders,
  ) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty || accountId <= 0) return;
    final key = storageKey(normalized, accountId);
    if (reminders.isEmpty) {
      await _storage.remove(key);
      return;
    }
    final sorted = [...reminders]
      ..sort((a, b) => a.remindAt.compareTo(b.remindAt));
    final encoded = jsonEncode({
      'version': _formatVersion,
      'reminders': [for (final r in sorted) r.toJson()],
    });
    await _storage.setString(key, encoded);
  }

  /// Deletes every stored reminder for `([host], [accountId])` (used on
  /// sign-out).
  Future<void> forget(String host, int accountId) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty || accountId <= 0) return;
    await _storage.remove(storageKey(normalized, accountId));
  }

  /// Reads all stored `(accountId, reminders)` entries belonging to [host] so
  /// any scheduled `LocalAlerts` can be canceled before wiping the host.
  Future<List<({int accountId, ChatMessageReminder reminder})>> readAllForHost(
    String host,
  ) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty) return const [];
    final prefix = hostPrefix(normalized);
    final keys = await _storage.getKeys();
    final found = <({int accountId, ChatMessageReminder reminder})>[];
    for (final key in keys) {
      if (!key.startsWith(prefix)) continue;
      final accountId = int.tryParse(key.substring(prefix.length));
      if (accountId == null || accountId <= 0) continue;
      final raw = await _storage.getString(key);
      if (raw == null || raw.isEmpty) continue;
      for (final reminder in _decodeReminders(raw)) {
        found.add((accountId: accountId, reminder: reminder));
      }
    }
    return found;
  }

  /// Deletes every stored reminder across all accounts for [host] (used when a
  /// Quark is removed or its address changes).
  Future<void> forgetHost(String host) async {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty) return;
    final prefix = hostPrefix(normalized);
    final keys = await _storage.getKeys();
    for (final key in keys) {
      if (key.startsWith(prefix)) {
        await _storage.remove(key);
      }
    }
  }

  static List<ChatMessageReminder> _decodeReminders(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != _formatVersion ||
          decoded['reminders'] is! List) {
        return const [];
      }
      final list = <ChatMessageReminder>[
        for (final item in decoded['reminders'] as List)
          ?ChatMessageReminder.tryFromJson(item),
      ]..sort((a, b) => a.remindAt.compareTo(b.remindAt));
      return List.unmodifiable(list);
    } on Object {
      return const [];
    }
  }
}
