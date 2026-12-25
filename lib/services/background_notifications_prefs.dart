import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persisted deduplication state for periodic background notification sync
/// (#5524). Tracks which bell notification keys and chat message IDs this
/// device has already alerted so repeated 15-minute wakes never buzz twice.
@immutable
class BackgroundNotificationsState {
  /// Creates background notification sync state.
  const BackgroundNotificationsState({
    this.initialized = false,
    this.seenNotificationKeys = const {},
    this.alertedChatMessages = const {},
  });

  /// Empty initial state before the first baseline sync seeds existing alerts.
  static const BackgroundNotificationsState initial =
      BackgroundNotificationsState();

  /// True once an initial sync has established a baseline without firing a
  /// burst of historical notifications.
  final bool initialized;

  /// Stable keys for bell notifications currently known on the server.
  final Set<String> seenNotificationKeys;

  /// Highest message ID alerted per chat channel ID on fallback background
  /// syncs.
  final Map<int, int> alertedChatMessages;
}

/// SharedPreferences store for [BackgroundNotificationsState].
abstract final class BackgroundNotificationsPrefs {
  static const _key = 'background_notifications_sync_state_v1';

  /// Reads stored deduplication state, returning [BackgroundNotificationsState.initial]
  /// when absent or malformed.
  static Future<BackgroundNotificationsState> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) {
      return BackgroundNotificationsState.initial;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return BackgroundNotificationsState.initial;
      }
      final seenRaw = decoded['seen'];
      final seen = <String>{
        if (seenRaw is List)
          for (final item in seenRaw)
            if (item is String && item.isNotEmpty) item,
      };
      final chatRaw = decoded['chat'];
      final chat = <int, int>{};
      if (chatRaw is Map) {
        for (final entry in chatRaw.entries) {
          final channelId = int.tryParse('${entry.key}');
          final msgId = (entry.value as num?)?.toInt();
          if (channelId != null && msgId != null && msgId > 0) {
            chat[channelId] = msgId;
          }
        }
      }
      return BackgroundNotificationsState(
        initialized: decoded['initialized'] == true,
        seenNotificationKeys: seen,
        alertedChatMessages: chat,
      );
    } on FormatException {
      return BackgroundNotificationsState.initial;
    }
  }

  /// Persists [state].
  static Future<void> save(BackgroundNotificationsState state) async {
    final prefs = await SharedPreferences.getInstance();
    final payload = jsonEncode({
      'initialized': state.initialized,
      'seen': state.seenNotificationKeys.toList()..sort(),
      'chat': {
        for (final entry in state.alertedChatMessages.entries)
          '${entry.key}': entry.value,
      },
    });
    await prefs.setString(_key, payload);
  }

  /// Clears stored deduplication state (such as on sign-out or account switch).
  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
