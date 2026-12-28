import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persisted play queue payload loaded from device storage.
typedef PlayQueueStoredData = ({
  Map<String, dynamic>? state,
  Map<String, dynamic>? context,
});

/// Loads the persisted play queue state and context from device storage.
typedef PlayQueueStoreLoad = Future<PlayQueueStoredData> Function();

/// Persists [state], and optionally [context] (with a smaller
/// [fallbackContext] used if the full context exceeds platform storage quotas).
typedef PlayQueueStoreSave =
    Future<void> Function(
      Map<String, Object?> state, {
      Map<String, Object?>? context,
      Map<String, Object?>? fallbackContext,
    });

/// Deletes the persisted play queue from device storage.
typedef PlayQueueStoreClear = Future<void> Function();

/// Saves the music play queue on this device (#4764, #3000), so it is still
/// there when the app starts again. Only one queue is ever saved: the one of
/// the account the app is signed in as, which `PlayQueueController` tags with
/// a hash of that sign-in and drops the moment the sign-in changes.
///
/// It is two JSON objects in shared preferences. The state (the track
/// playing, the tracks queued by hand, source metadata, session history,
/// shuffle mode, repeat, and resume position) changes with every track; the
/// context (the album or list played from, encoded compactly in schema v2,
/// and its order) only when a new one starts or shuffle turns, so moving on a
/// track never rewrites a whole library's worth of songs. Writes happen one
/// after another, in the order they were asked for, so an older state never
/// lands on top of a newer one. Saving is best effort: if a large context
/// hits a storage quota, [save] retries with [fallbackContext] so the active
/// track, manual queue, and a bounded context window still survive reload.
abstract final class PlayQueueStore {
  /// The shared-preferences key of the queue's state.
  static const stateKey = 'play_queue_state';

  /// The shared-preferences key of the queue's context.
  static const contextKey = 'play_queue_context';

  /// The last write asked for; each new one waits on it.
  /// Idle once the last write ends: a finished future belongs to the zone that made
  /// it, and a test's fake clock never finishes waiting for one from outside (#5770).
  static Future<void> _writes = SynchronousFuture(null);

  /// Runs [write] after every write asked for before it.
  static Future<void> _inOrder(
    String what,
    Future<void> Function(SharedPreferences prefs) write,
  ) {
    late final Future<void> mine;
    mine = _writes.then((_) async {
      try {
        await write(await SharedPreferences.getInstance());
      } on Object catch (e) {
        debugPrint('[play_queue_store.dart] $what failed: $e');
      }
      if (identical(_writes, mine)) _writes = SynchronousFuture(null);
    });
    return _writes = mine;
  }

  /// The saved state and context, each null when there is none. A saved
  /// queue that cannot be read is deleted, and reads as none.
  static Future<PlayQueueStoredData> load() async {
    await _writes;
    try {
      final prefs = await SharedPreferences.getInstance();
      return (
        state: _decode(prefs.getString(stateKey)),
        context: _decode(prefs.getString(contextKey)),
      );
    } on Object catch (e) {
      debugPrint('[play_queue_store.dart] load failed: $e');
      await clear();
      return (state: null, context: null);
    }
  }

  /// Saves [state], and [context] too when it is given. If writing [context]
  /// fails (for example a browser `QuotaExceededError` on a very large
  /// library), retries with [fallbackContext] when provided.
  static Future<void> save(
    Map<String, Object?> state, {
    Map<String, Object?>? context,
    Map<String, Object?>? fallbackContext,
  }) {
    // Encoded now, while the queue is as it was when this was asked for.
    final encodedState = jsonEncode(state);
    final encodedContext = context == null ? null : jsonEncode(context);
    final encodedFallback = fallbackContext == null
        ? null
        : jsonEncode(fallbackContext);
    return _inOrder('save', (prefs) async {
      if (encodedContext != null) {
        try {
          await prefs.setString(contextKey, encodedContext);
        } on Object catch (e) {
          debugPrint('[play_queue_store.dart] context save failed: $e');
          if (encodedFallback != null) {
            await prefs.setString(contextKey, encodedFallback);
          }
        }
      }
      await prefs.setString(stateKey, encodedState);
    });
  }

  /// Forgets the saved queue.
  static Future<void> clear() => _inOrder('clear', (prefs) async {
    await prefs.remove(stateKey);
    await prefs.remove(contextKey);
  });

  static Map<String, dynamic>? _decode(String? raw) {
    if (raw == null) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('saved play queue is not an object');
    }
    return decoded;
  }
}
