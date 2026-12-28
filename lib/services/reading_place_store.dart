import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/book_offline_sync.dart'
    show BookOfflinePendingPlace;
import 'package:quark/utils/book_reader_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local cache of the reader's last place per book (#4849), backed by
/// `SharedPreferences`.
///
/// Entries are keyed by Quark host and account ([quarkAccountScope]) and by
/// drive serial plus canonical book path, so accounts and servers never
/// collide and LAN-to-remote switches keep the same scope. Writes run in
/// order so an older save never overwrites a newer one.
abstract final class ReadingPlaceStore {
  /// The `SharedPreferences` key holding the JSON map of cached book places.
  static const prefsKey = 'book_reading_places';

  /// The `SharedPreferences` key holding this install's stable device id.
  static const deviceIdKey = 'book_reading_device_id';

  static const _alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

  /// The last write asked for; each new one waits on it.
  /// Idle once the last write ends: a finished future belongs to the zone that made
  /// it, and a test's fake clock never finishes waiting for one from outside (#5770).
  static Future<void> _writes = SynchronousFuture(null);

  static Future<void> _inOrder(
    String what,
    Future<void> Function(SharedPreferences prefs) write, {
    SharedPreferences? prefs,
  }) {
    late final Future<void> mine;
    mine = _writes.then((_) async {
      try {
        await write(prefs ?? await SharedPreferences.getInstance());
      } on Object catch (e) {
        debugPrint('[reading_place_store.dart] $what failed: $e');
      }
      if (identical(_writes, mine)) _writes = SynchronousFuture(null);
    });
    return _writes = mine;
  }

  /// Canonical storage key for one book under [scope] (defaults to
  /// [quarkAccountScope]).
  static String entryKey(String relPath, {String? serial, String? scope}) {
    final activeScope = scope ?? quarkAccountScope;
    final cleanPath = relPath.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final cleanSerial = (serial ?? '').trim();
    return '$activeScope\u0000$cleanSerial\u0000$cleanPath';
  }

  /// Stable identifier for this install, created on first use and persisted
  /// in `SharedPreferences`.
  static Future<String> deviceId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(deviceIdKey);
      if (stored != null && stored.isNotEmpty) return stored;
      final random = Random.secure();
      final id = [
        for (var i = 0; i < 24; i++)
          _alphabet[random.nextInt(_alphabet.length)],
      ].join();
      await prefs.setString(deviceIdKey, id);
      return id;
    } on Object catch (e) {
      debugPrint('[reading_place_store.dart] deviceId failed: $e');
      return '';
    }
  }

  /// Reads the cached place for the book at [relPath], or null when none is
  /// stored or storage cannot be read.
  static Future<LocalReadingPlace?> read(
    String relPath, {
    String? serial,
    String? scope,
  }) async {
    await _writes;
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = _decodeAll(prefs.getString(prefsKey));
      final raw = map[entryKey(relPath, serial: serial, scope: scope)];
      return raw is Map<String, dynamic>
          ? LocalReadingPlace.fromJson(raw)
          : null;
    } on Object catch (e) {
      debugPrint('[reading_place_store.dart] read failed: $e');
      return null;
    }
  }

  /// Saves [place] for the book at [relPath], replacing any older entry for
  /// the same scope and book.
  static Future<void> write(
    String relPath,
    LocalReadingPlace place, {
    String? serial,
    String? scope,
  }) {
    final key = entryKey(relPath, serial: serial, scope: scope);
    final payload = place.toJson();
    return _inOrder('write', (prefs) async {
      final map = _decodeAll(prefs.getString(prefsKey));
      map[key] = payload;
      _trimIfNeeded(map);
      await prefs.setString(prefsKey, jsonEncode(map));
    });
  }

  /// Removes the cached place for the book at [relPath].
  static Future<void> delete(String relPath, {String? serial, String? scope}) {
    final key = entryKey(relPath, serial: serial, scope: scope);
    return _inOrder('delete', (prefs) async {
      final map = _decodeAll(prefs.getString(prefsKey));
      if (map.remove(key) != null) {
        await prefs.setString(prefsKey, jsonEncode(map));
      }
    });
  }

  /// Lists every cached reading place under [scope] (defaults to
  /// [quarkAccountScope]), keyed by `Book.key`.
  static Future<Map<String, LocalReadingPlace>> listForScope({
    String? scope,
  }) async {
    await _writes;
    final activeScope = scope ?? quarkAccountScope;
    final prefix = '$activeScope\u0000';
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = _decodeAll(prefs.getString(prefsKey));
      final result = <String, LocalReadingPlace>{};
      for (final entry in map.entries) {
        if (!entry.key.startsWith(prefix)) continue;
        final raw = entry.value;
        if (raw is! Map<String, dynamic>) continue;
        final place = LocalReadingPlace.fromJson(raw);
        if (place == null) continue;
        final rest = entry.key.substring(prefix.length);
        final sep = rest.indexOf('\u0000');
        if (sep < 0) continue;
        final serial = rest.substring(0, sep);
        final relPath = rest.substring(sep + 1);
        final bookKey = serial.isEmpty ? relPath : '${serial}_$relPath';
        result[bookKey] = place;
      }
      return result;
    } on Object catch (e) {
      debugPrint('[reading_place_store.dart] listForScope failed: $e');
      return const {};
    }
  }

  /// Lists every unsynced (`pendingSync == true`) reading place under [scope]
  /// (defaults to [quarkAccountScope]) for reconnect sync-back (#4920).
  static Future<List<BookOfflinePendingPlace>> listPending({
    String? scope,
  }) async {
    await _writes;
    final activeScope = scope ?? quarkAccountScope;
    final prefix = '$activeScope\u0000';
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = _decodeAll(prefs.getString(prefsKey));
      final pending = <BookOfflinePendingPlace>[];
      for (final entry in map.entries) {
        if (!entry.key.startsWith(prefix)) continue;
        final raw = entry.value;
        if (raw is! Map<String, dynamic>) continue;
        final place = LocalReadingPlace.fromJson(raw);
        if (place == null || !place.pendingSync) continue;
        final rest = entry.key.substring(prefix.length);
        final sep = rest.indexOf('\u0000');
        if (sep < 0) continue;
        final serial = rest.substring(0, sep);
        final relPath = rest.substring(sep + 1);
        pending.add(
          BookOfflinePendingPlace(
            relPath: relPath,
            serial: serial,
            place: place,
          ),
        );
      }
      return pending;
    } on Object catch (e) {
      debugPrint('[reading_place_store.dart] listPending failed: $e');
      return const [];
    }
  }

  /// Removes every cached reading place belonging to [host] (and only
  /// [account] when given), used on sign-out and host removal (#4920).
  static Future<void> clearScope({
    required String host,
    String? account,
    SharedPreferences? prefs,
  }) {
    final trimmedHost = host.trim();
    if (trimmedHost.isEmpty) return Future.value();
    final exactPrefix = account != null && account.trim().isNotEmpty
        ? '$trimmedHost\u0000${account.trim()}\u0000'
        : '$trimmedHost\u0000';
    return _inOrder('clearScope', (resolvedPrefs) async {
      final map = _decodeAll(resolvedPrefs.getString(prefsKey));
      final before = map.length;
      map.removeWhere((k, _) => k.startsWith(exactPrefix));
      if (map.length != before) {
        await resolvedPrefs.setString(prefsKey, jsonEncode(map));
      }
    }, prefs: prefs);
  }

  static Map<String, Object?> _decodeAll(String? raw) {
    if (raw == null || raw.isEmpty) return <String, Object?>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return Map<String, Object?>.from(decoded);
      }
    } on FormatException {
      // Fall through and start fresh on corrupt local cache.
    }
    return <String, Object?>{};
  }

  /// Drops the oldest already-synced entries when the cache exceeds
  /// [BookReaderConfig.maxCachedPlaces]. Unsynced entries are always kept.
  static void _trimIfNeeded(Map<String, Object?> map) {
    if (map.length <= BookReaderConfig.maxCachedPlaces) return;
    final synced = <(String, DateTime)>[];
    for (final entry in map.entries) {
      final raw = entry.value;
      if (raw is! Map<String, dynamic>) {
        synced.add((entry.key, DateTime.fromMillisecondsSinceEpoch(0)));
        continue;
      }
      final place = LocalReadingPlace.fromJson(raw);
      if (place == null) {
        synced.add((entry.key, DateTime.fromMillisecondsSinceEpoch(0)));
      } else if (!place.pendingSync) {
        synced.add((entry.key, place.updatedAt));
      }
    }
    synced.sort((a, b) => a.$2.compareTo(b.$2));
    final toDrop = map.length - BookReaderConfig.maxCachedPlaces;
    for (final (key, _) in synced.take(toDrop)) {
      map.remove(key);
    }
  }
}
