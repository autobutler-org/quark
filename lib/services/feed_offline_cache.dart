import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/feed_state_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Per-feed policy governing remote article images (#3716).
enum FeedImagePolicy {
  /// Default: fetch rewritten `data-quark-image` assets through Quark's
  /// authenticated, SSRF-safe proxy endpoint.
  proxy,

  /// Opt-in: block all remote images automatically and show a one-tap
  /// placeholder to load via the Quark proxy on demand.
  block,
}

/// Cached feed subscriptions and sanitized entries persisted for offline reading.
@immutable
class FeedOfflineSnapshot {
  /// Creates an offline feed snapshot.
  const FeedOfflineSnapshot({
    required this.feeds,
    required this.entries,
    this.savedAt,
  });

  /// Cached subscriptions owned by the scoped account.
  final List<FeedSubscription> feeds;

  /// Cached entries (sorted newest-first when persisted).
  final List<FeedEntry> entries;

  /// UTC timestamp when this snapshot was written, or null if unknown.
  final DateTime? savedAt;
}

/// Persists synced subscriptions, sanitized entries, and per-feed remote image
/// preferences in [SharedPreferences] for offline reading (#3716).
///
/// Every entry is strictly scoped by active Quark host and username (via
/// [FeedStateController.defaultScope]) and bounded in entry count, per-entry
/// HTML length, and serialized JSON size so storage remains compact.
class FeedOfflineCache {
  /// Builds an offline cache helper; tests inject [loadPrefs], [scope], or [now].
  FeedOfflineCache({
    Future<SharedPreferences> Function() loadPrefs =
        SharedPreferences.getInstance,
    String Function()? scope,
    DateTime Function()? now,
  }) : _loadPrefs = loadPrefs,
       _scope = scope ?? FeedStateController.defaultScope,
       _now = now ?? DateTime.now;

  /// Shared application-wide instance.
  static final FeedOfflineCache instance = FeedOfflineCache();

  /// Maximum number of entries retained in the offline reading cache.
  static const int maxCachedEntries = 200;

  /// Maximum HTML character count kept per cached entry body.
  static const int maxEntryContentChars = 200000;

  /// Maximum encoded JSON payload size stored in [SharedPreferences].
  static const int maxPayloadBytes = 4 * 1024 * 1024;

  /// Derives the [SharedPreferences] key for cached subscriptions & entries.
  @visibleForTesting
  static String cacheKeyForScope(String scope) =>
      'feedOffline.cache.${base64Url.encode(utf8.encode(scope))}';

  /// Derives the [SharedPreferences] key for per-feed remote image policies.
  @visibleForTesting
  static String imagePoliciesKeyForScope(String scope) =>
      'feedOffline.imagePolicies.${base64Url.encode(utf8.encode(scope))}';

  final Future<SharedPreferences> Function() _loadPrefs;
  final String Function() _scope;
  final DateTime Function() _now;

  /// Loads the cached subscriptions and entries for the active host + username,
  /// or null if no valid snapshot is stored.
  Future<FeedOfflineSnapshot?> loadCache() async {
    final targetScope = _scope();
    try {
      final prefs = await _loadPrefs();
      if (_scope() != targetScope) return null;
      final raw = prefs.getString(cacheKeyForScope(targetScope));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;

      final feeds = (decoded['feeds'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(FeedSubscription.fromJson)
          .where((f) => f.id > 0)
          .toList(growable: false);
      final entries = (decoded['entries'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(FeedEntry.fromJson)
          .where((e) => e.id > 0)
          .toList(growable: false);

      final rawSavedAt = decoded['savedAt'];
      final savedAt = rawSavedAt is String
          ? DateTime.tryParse(rawSavedAt)?.toUtc()
          : null;

      return FeedOfflineSnapshot(
        feeds: feeds,
        entries: entries,
        savedAt: savedAt,
      );
    } on FormatException {
      return null;
    } catch (e) {
      debugPrint('feeds: failed to load offline cache: $e');
      return null;
    }
  }

  /// Persists [feeds] and [entries] under the active host + username scope,
  /// prioritizing starred entries and newest entries within strict bounds.
  Future<void> saveCache({
    required List<FeedSubscription> feeds,
    required List<FeedEntry> entries,
  }) async {
    final targetScope = _scope();
    try {
      final prefs = await _loadPrefs();
      if (_scope() != targetScope) return;

      final bounded = _selectBoundedEntries(entries);
      final feedJson = [for (final feed in feeds) feed.toJson()];
      final savedAt = _now().toUtc().toIso8601String();

      var candidate = bounded;
      var encoded = _encodeSnapshot(feedJson, candidate, savedAt);
      while (utf8.encode(encoded).length > maxPayloadBytes &&
          candidate.isNotEmpty) {
        final removeIndex = candidate.lastIndexWhere((e) => !e.starred);
        final dropAt = removeIndex >= 0 ? removeIndex : candidate.length - 1;
        candidate = [...candidate]..removeAt(dropAt);
        encoded = _encodeSnapshot(feedJson, candidate, savedAt);
      }

      await prefs.setString(cacheKeyForScope(targetScope), encoded);
    } catch (e) {
      debugPrint('feeds: failed to persist offline cache: $e');
    }
  }

  /// Removes the cached subscriptions and entries for the active scope.
  Future<void> clearCache() async {
    final targetScope = _scope();
    try {
      final prefs = await _loadPrefs();
      if (_scope() != targetScope) return;
      await prefs.remove(cacheKeyForScope(targetScope));
    } catch (e) {
      debugPrint('feeds: failed to clear offline cache: $e');
    }
  }

  /// Loads per-feed remote image preferences (`proxy` default / `block` opt-in)
  /// for the active host + username scope.
  Future<Map<int, FeedImagePolicy>> loadImagePolicies() async {
    final targetScope = _scope();
    try {
      final prefs = await _loadPrefs();
      if (_scope() != targetScope) return const {};
      final raw = prefs.getString(imagePoliciesKeyForScope(targetScope));
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final result = <int, FeedImagePolicy>{};
      for (final entry in decoded.entries) {
        final feedId = int.tryParse('${entry.key}');
        if (feedId == null || feedId <= 0) continue;
        if (entry.value == FeedImagePolicy.block.name) {
          result[feedId] = FeedImagePolicy.block;
        } else if (entry.value == FeedImagePolicy.proxy.name) {
          result[feedId] = FeedImagePolicy.proxy;
        }
      }
      return result;
    } on FormatException {
      return const {};
    } catch (e) {
      debugPrint('feeds: failed to load feed image policies: $e');
      return const {};
    }
  }

  /// Persists the remote image preference for [feedId] under the active scope.
  Future<void> setImagePolicy(int feedId, FeedImagePolicy policy) async {
    if (feedId <= 0) return;
    final targetScope = _scope();
    try {
      final prefs = await _loadPrefs();
      if (_scope() != targetScope) return;
      final current = Map<int, FeedImagePolicy>.from(await loadImagePolicies());
      if (policy == FeedImagePolicy.proxy) {
        current.remove(feedId);
      } else {
        current[feedId] = policy;
      }
      final key = imagePoliciesKeyForScope(targetScope);
      if (current.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(
          key,
          jsonEncode({
            for (final e in current.entries) '${e.key}': e.value.name,
          }),
        );
      }
    } catch (e) {
      debugPrint('feeds: failed to save feed image policy: $e');
    }
  }

  List<FeedEntry> _selectBoundedEntries(List<FeedEntry> entries) {
    final byId = <int, FeedEntry>{};
    for (final entry in entries) {
      if (entry.id > 0) {
        byId[entry.id] = entry;
      }
    }
    final sorted = byId.values.toList(growable: false)..sort(_compareNewest);

    final starred = sorted.where((e) => e.starred).toList(growable: false);
    final unstarred = sorted.where((e) => !e.starred).toList(growable: false);

    final kept = <FeedEntry>[];
    if (starred.length >= maxCachedEntries) {
      kept.addAll(starred.take(maxCachedEntries));
    } else {
      kept.addAll(starred);
      kept.addAll(unstarred.take(maxCachedEntries - starred.length));
      kept.sort(_compareNewest);
    }

    return [
      for (final entry in kept)
        entry.content.length <= maxEntryContentChars
            ? entry
            : FeedEntry(
                id: entry.id,
                feedId: entry.feedId,
                guid: entry.guid,
                url: entry.url,
                title: entry.title,
                author: entry.author,
                publishedAt: entry.publishedAt,
                fetchedAt: entry.fetchedAt,
                content: entry.content.substring(0, maxEntryContentChars),
                read: entry.read,
                readAt: entry.readAt,
                starred: entry.starred,
                images: entry.images,
              ),
    ];
  }

  static int _compareNewest(FeedEntry a, FeedEntry b) {
    final cmp = b.effectiveTimestamp.compareTo(a.effectiveTimestamp);
    return cmp != 0 ? cmp : b.id.compareTo(a.id);
  }

  static String _encodeSnapshot(
    List<Map<String, dynamic>> feeds,
    List<FeedEntry> entries,
    String savedAt,
  ) => jsonEncode({
    'savedAt': savedAt,
    'feeds': feeds,
    'entries': [for (final entry in entries) entry.toJson()],
  });
}
