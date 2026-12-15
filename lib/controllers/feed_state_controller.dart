import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/feeds_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Coordinates feed subscriptions, entry read/starred state, durable offline
/// queueing, reconnect reconciliation, and cross-device `feed_state_changed`
/// updates (#3719).
///
/// Offline edits are persisted per Quark host and username in
/// [SharedPreferences] so multi-Quark and multi-account data never cross-leaks.
/// Repeated offline edits and server reconciliation enforce #3719's conflict
/// rule: read wins over unread, and starred wins over unstarred.
class FeedStateController extends ChangeNotifier {
  /// Builds a feed state controller. Collaborators default to the real
  /// services and [EventsService.instance]; tests inject fakes.
  FeedStateController({
    Future<List<FeedSubscription>> Function() listFeeds =
        FeedsService.listFeeds,
    Future<FeedEntryListResult> Function({
          int? feedId,
          String? folder,
          bool unreadOnly,
          bool starredOnly,
          int? limit,
          int? offset,
        })
        listEntries =
        FeedsService.listEntries,
    Future<FeedEntryState> Function(int id, {bool? read, bool? starred})
        updateEntryState =
        FeedsService.updateEntryState,
    Future<FeedReconcileResult> Function(List<FeedStateOp> items)
        reconcileEntryStates =
        FeedsService.reconcileEntryStates,
    Future<int> Function({int? feedId, String? folder, DateTime? before})
        markAllRead =
        FeedsService.markAllRead,
    Future<SharedPreferences> Function() loadPrefs =
        SharedPreferences.getInstance,
    String Function()? scope,
    Stream<FileEvent>? events,
    Stream<void>? connections,
    DateTime Function()? now,
  }) : _listFeeds = listFeeds,
       _listEntries = listEntries,
       _updateEntryState = updateEntryState,
       _reconcileEntryStates = reconcileEntryStates,
       _markAllRead = markAllRead,
       _loadPrefs = loadPrefs,
       _scope = scope ?? defaultScope,
       _eventStream = events,
       _connectionStream = connections,
       _now = now ?? DateTime.now;

  /// Shared application-wide instance.
  static final FeedStateController instance = FeedStateController();

  /// Returns the current host + username scope key so multi-Quark and
  /// multi-account offline queues stay isolated.
  static String defaultScope() {
    final rawHost = AppSettings.instance.activeHost ?? apiBaseUrl;
    var host = normalizeHostAddress(rawHost);
    if (host.length > 1 && host.endsWith('/')) {
      host = host.substring(0, host.length - 1);
    }
    final user = AppSettings.instance.username ?? '';
    return '$host\u0000$user';
  }

  /// Derives the [SharedPreferences] key for [scope].
  @visibleForTesting
  static String storageKeyForScope(String scope) =>
      'feedState.queue.${base64Url.encode(utf8.encode(scope))}';

  final Future<List<FeedSubscription>> Function() _listFeeds;
  final Future<FeedEntryListResult> Function({
    int? feedId,
    String? folder,
    bool unreadOnly,
    bool starredOnly,
    int? limit,
    int? offset,
  })
  _listEntries;
  final Future<FeedEntryState> Function(int id, {bool? read, bool? starred})
  _updateEntryState;
  final Future<FeedReconcileResult> Function(List<FeedStateOp> items)
  _reconcileEntryStates;
  final Future<int> Function({int? feedId, String? folder, DateTime? before})
  _markAllRead;
  final Future<SharedPreferences> Function() _loadPrefs;
  final String Function() _scope;
  final Stream<FileEvent>? _eventStream;
  final Stream<void>? _connectionStream;
  final DateTime Function() _now;

  StreamSubscription<FileEvent>? _eventsSub;
  StreamSubscription<void>? _connectionsSub;
  bool _disposed = false;

  String? _loadedScope;
  String? _loadingScope;
  Future<void>? _loadingFuture;
  Future<void>? _flushing;

  List<FeedSubscription> _feeds = const [];
  final Map<int, FeedEntry> _entries = {};
  final Map<int, FeedEntryState> _knownStates = {};
  final Map<int, int> _entryFeedIds = {};
  final Map<int, bool> _serverReadByEntry = {};
  final Map<int, int> _serverUnreadCounts = {};
  final Map<int, int> _unreadCounts = {};
  final Map<int, FeedStateOp> _pendingStateOps = {};
  final List<FeedMarkAllReadOp> _pendingMarkAllReadOps = [];

  /// Subscribed feeds from the last load/update, with optimistic unread counts.
  List<FeedSubscription> get feeds {
    _syncScopeIfChanged();
    return List.unmodifiable(_feeds);
  }

  /// Loaded entries keyed by entry id, reflecting optimistic and synced state.
  List<FeedEntry> get entries {
    _syncScopeIfChanged();
    return List.unmodifiable(_entries.values);
  }

  /// Looks up a loaded entry by [entryId].
  FeedEntry? entryById(int entryId) {
    _syncScopeIfChanged();
    return _entries[entryId];
  }

  /// Looks up known state for [entryId] even if its full article is not loaded.
  FeedEntryState? stateOf(int entryId) {
    _syncScopeIfChanged();
    return _knownStates[entryId];
  }

  /// Current unread count for [feedId].
  int unreadCountOf(int feedId) {
    _syncScopeIfChanged();
    return _unreadCounts[feedId] ?? 0;
  }

  /// Unread counts mapped by feed id.
  Map<int, int> get unreadCounts {
    _syncScopeIfChanged();
    return Map.unmodifiable(_unreadCounts);
  }

  /// Total unread count across all known feeds.
  int get totalUnreadCount {
    _syncScopeIfChanged();
    var sum = 0;
    for (final count in _unreadCounts.values) {
      sum += count;
    }
    return sum;
  }

  /// Queued per-entry offline operations keyed by entry id.
  Map<int, FeedStateOp> get pendingStateOps {
    _syncScopeIfChanged();
    return Map.unmodifiable(_pendingStateOps);
  }

  /// Queued offline mark-all-read operations in FIFO order.
  List<FeedMarkAllReadOp> get pendingMarkAllReadOps {
    _syncScopeIfChanged();
    return List.unmodifiable(_pendingMarkAllReadOps);
  }

  /// Whether any offline operation is still queued for reconciliation.
  bool get hasPendingOperations {
    _syncScopeIfChanged();
    return _pendingStateOps.isNotEmpty || _pendingMarkAllReadOps.isNotEmpty;
  }

  /// Ensures the active host/account's persisted offline queue is loaded and
  /// starts listening for real-time events and reconnects.
  Future<void> ensureLoaded() async {
    _follow();
    final target = _scope();
    if (_loadedScope == target) return;
    _resetMemoryForScope(target);
    if (_loadingFuture != null && _loadingScope == target) {
      await _loadingFuture;
      return;
    }
    final future = _loadQueueForScope(target);
    _loadingScope = target;
    _loadingFuture = future;
    await future;
  }

  Future<void> _loadQueueForScope(String targetScope) async {
    try {
      final prefs = await _loadPrefs();
      if (_disposed || _scope() != targetScope) return;
      final raw = prefs.getString(storageKeyForScope(targetScope));
      _pendingStateOps.clear();
      _pendingMarkAllReadOps.clear();
      if (raw != null && raw.isNotEmpty) {
        _decodeQueue(raw);
      }
      _loadedScope = targetScope;
      _applyPendingOverlays();
      _notify();
    } catch (e) {
      debugPrint('feeds: failed to load offline queue: $e');
      if (!_disposed && _scope() == targetScope) {
        _loadedScope = targetScope;
      }
    } finally {
      if (_loadingScope == targetScope) {
        _loadingScope = null;
        _loadingFuture = null;
      }
    }
  }

  void _decodeQueue(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final rawStates = decoded['stateOps'];
      if (rawStates is List) {
        for (final item in rawStates.whereType<Map<String, dynamic>>()) {
          final op = FeedStateOp.fromJson(item);
          if (op.entryId <= 0 || (op.read == null && op.starred == null)) {
            continue;
          }
          final prev = _pendingStateOps[op.entryId];
          _pendingStateOps[op.entryId] = prev == null ? op : prev.merge(op);
        }
      }
      final rawMarks = decoded['markAllReadOps'];
      if (rawMarks is List) {
        for (final item in rawMarks.whereType<Map<String, dynamic>>()) {
          final op = FeedMarkAllReadOp.fromJson(item);
          if (!_pendingMarkAllReadOps.contains(op)) {
            _pendingMarkAllReadOps.add(op);
          }
        }
      }
      final rawFeeds = decoded['entryFeeds'];
      if (rawFeeds is Map) {
        for (final entry in rawFeeds.entries) {
          final eid = int.tryParse('${entry.key}');
          final fid = (entry.value as num?)?.toInt();
          if (eid != null && fid != null && _pendingStateOps.containsKey(eid)) {
            _entryFeedIds[eid] = fid;
          }
        }
      }
    } on FormatException {
      // Ignore corrupt persisted queue data rather than crashing startup.
    }
  }

  /// Replaces in-memory feed subscriptions and unread counts while keeping any
  /// queued offline operations overlaid on top.
  void setFeeds(List<FeedSubscription> feeds) {
    _syncScopeIfChanged();
    _follow();
    _feeds = feeds.toList(growable: false);
    _serverUnreadCounts
      ..clear()
      ..addEntries(feeds.map((f) => MapEntry(f.id, f.unreadCount)));
    _applyPendingOverlays();
    _notify();
  }

  /// Replaces or merges loaded entries while keeping any queued offline
  /// operations overlaid on top.
  void setEntries(List<FeedEntry> entries, {bool replace = true}) {
    _syncScopeIfChanged();
    _follow();
    if (replace) {
      _entries.clear();
    }
    for (final entry in entries) {
      _entries[entry.id] = entry;
      _entryFeedIds[entry.id] = entry.feedId;
      _serverReadByEntry[entry.id] = entry.read;
      _knownStates[entry.id] = FeedEntryState(
        entryId: entry.id,
        feedId: entry.feedId,
        read: entry.read,
        readAt: entry.readAt,
        starred: entry.starred,
        updatedAt:
            _knownStates[entry.id]?.updatedAt ?? entry.effectiveTimestamp,
      );
    }
    _applyPendingOverlays();
    _notify();
  }

  /// Refreshes subscriptions and matching entries from the Quark, overlaying
  /// any queued offline edits so local state never regresses.
  Future<void> refresh({
    int? feedId,
    String? folder,
    bool unreadOnly = false,
    bool starredOnly = false,
    int? limit,
    int? offset,
  }) async {
    await ensureLoaded();
    final targetScope = _scope();
    final loadedFeeds = await _listFeeds();
    final entryPage = await _listEntries(
      feedId: feedId,
      folder: folder,
      unreadOnly: unreadOnly,
      starredOnly: starredOnly,
      limit: limit,
      offset: offset,
    );
    if (_disposed || _scope() != targetScope) return;
    _feeds = loadedFeeds;
    _serverUnreadCounts
      ..clear()
      ..addEntries(loadedFeeds.map((f) => MapEntry(f.id, f.unreadCount)));
    _entries.clear();
    for (final entry in entryPage.entries) {
      _entries[entry.id] = entry;
      _entryFeedIds[entry.id] = entry.feedId;
      _serverReadByEntry[entry.id] = entry.read;
      _knownStates[entry.id] = FeedEntryState(
        entryId: entry.id,
        feedId: entry.feedId,
        read: entry.read,
        readAt: entry.readAt,
        starred: entry.starred,
        updatedAt:
            _knownStates[entry.id]?.updatedAt ?? entry.effectiveTimestamp,
      );
    }
    _applyPendingOverlays();
    _notify();
  }

  /// Marks [entryId] read or unread optimistically, persisting offline edits
  /// under the conflict rule when the Quark is unreachable.
  Future<void> setRead(int entryId, bool read) =>
      _updateState(entryId, read: read);

  /// Stars or clears the star on [entryId] optimistically, persisting offline
  /// edits under the conflict rule when the Quark is unreachable.
  Future<void> setStarred(int entryId, bool starred) =>
      _updateState(entryId, starred: starred);

  Future<void> _updateState(int entryId, {bool? read, bool? starred}) async {
    if (read == null && starred == null) return;
    await ensureLoaded();
    final targetScope = _scope();

    final prevEntry = _entries[entryId];
    final prevKnown = _knownStates[entryId];
    final feedId =
        prevEntry?.feedId ?? prevKnown?.feedId ?? _entryFeedIds[entryId];
    final prevUnread = feedId != null ? _unreadCounts[feedId] : null;
    final prevServerUnread = feedId != null
        ? _serverUnreadCounts[feedId]
        : null;
    final prevRead = prevEntry?.read ?? prevKnown?.read ?? false;
    final prevReadAt = prevEntry?.readAt ?? prevKnown?.readAt;
    final prevStarred = prevEntry?.starred ?? prevKnown?.starred ?? false;
    final now = _now().toUtc();

    final nextRead = read ?? prevRead;
    final nextReadAt = read == null
        ? prevReadAt
        : (read ? (prevReadAt ?? now) : null);
    final nextStarred = starred ?? prevStarred;

    _applyLocalEntryMutation(
      entryId: entryId,
      feedId: feedId,
      read: nextRead,
      readAt: nextReadAt,
      starred: nextStarred,
      updatedAt: now,
    );
    _notify();

    try {
      final serverState = await _updateEntryState(
        entryId,
        read: read,
        starred: starred,
      );
      if (_disposed || _scope() != targetScope) return;

      final pending = _pendingStateOps[entryId];
      if (pending != null) {
        final remainingRead = read != null ? null : pending.read;
        final remainingStarred = starred != null ? null : pending.starred;
        if (remainingRead == null && remainingStarred == null) {
          _pendingStateOps.remove(entryId);
        } else {
          _pendingStateOps[entryId] = FeedStateOp(
            entryId: entryId,
            read: remainingRead,
            starred: remainingStarred,
          );
        }
        await _persistQueue(targetScope);
      }

      _recordServerState(serverState);
      final remaining = _pendingStateOps[entryId];
      final effectiveRead = serverState.read || (remaining?.read == true);
      final effectiveStarred =
          serverState.starred || (remaining?.starred == true);
      _applyLocalEntryMutation(
        entryId: entryId,
        feedId: serverState.feedId,
        read: effectiveRead,
        readAt: effectiveRead ? (serverState.readAt ?? now) : null,
        starred: effectiveStarred,
        updatedAt: serverState.updatedAt,
      );
      _recomputeAllUnreadCounts();
      _notify();
    } catch (e) {
      if (_disposed || _scope() != targetScope) return;
      if (_isTransientError(e)) {
        final op = FeedStateOp(entryId: entryId, read: read, starred: starred);
        final existing = _pendingStateOps[entryId];
        final merged = existing == null ? op : existing.merge(op);
        _pendingStateOps[entryId] = merged;

        // Re-align local state with the conflict-resolved queued op (e.g. an
        // offline read:false after an offline read:true keeps read:true).
        final resolvedRead = merged.read ?? prevRead;
        final resolvedReadAt = merged.read == null
            ? prevReadAt
            : (resolvedRead ? (prevReadAt ?? now) : null);
        final resolvedStarred = merged.starred ?? prevStarred;
        _applyLocalEntryMutation(
          entryId: entryId,
          feedId: feedId,
          read: resolvedRead,
          readAt: resolvedReadAt,
          starred: resolvedStarred,
          updatedAt: now,
        );
        _recomputeAllUnreadCounts();
        await _persistQueue(targetScope);
        _notify();
        return;
      }

      // Permanent 4xx rejection: roll back optimistic local state.
      if (prevEntry != null) {
        _entries[entryId] = prevEntry;
      } else {
        _entries.remove(entryId);
      }
      if (prevKnown != null) {
        _knownStates[entryId] = prevKnown;
      } else {
        _knownStates.remove(entryId);
      }
      if (feedId != null) {
        if (prevUnread != null) {
          _unreadCounts[feedId] = prevUnread;
        } else {
          _unreadCounts.remove(feedId);
        }
        if (prevServerUnread != null) {
          _serverUnreadCounts[feedId] = prevServerUnread;
        } else {
          _serverUnreadCounts.remove(feedId);
        }
        _syncFeedListUnreadCounts();
      }
      _notify();
      rethrow;
    }
  }

  /// Marks matching entries read optimistically and calls `POST /feeds/mark-read`
  /// in one operation, queueing persistently if offline.
  Future<void> markAllRead({
    int? feedId,
    String? folder,
    DateTime? before,
  }) async {
    await ensureLoaded();
    final targetScope = _scope();
    final op = FeedMarkAllReadOp(
      feedId: feedId,
      folder: folder,
      before: before?.toUtc(),
    );

    final prevEntries = Map<int, FeedEntry>.from(_entries);
    final prevStates = Map<int, FeedEntryState>.from(_knownStates);
    final prevServerRead = Map<int, bool>.from(_serverReadByEntry);
    final prevServerUnread = Map<int, int>.from(_serverUnreadCounts);
    final prevUnread = Map<int, int>.from(_unreadCounts);
    final prevFeeds = _feeds.toList(growable: false);

    _applyMarkAllReadLocally(op, _now().toUtc(), updateServerState: false);
    _notify();

    try {
      await _markAllRead(feedId: feedId, folder: folder, before: before);
      if (_disposed || _scope() != targetScope) return;
      _applyMarkAllReadLocally(op, _now().toUtc(), updateServerState: true);
      _notify();
    } catch (e) {
      if (_disposed || _scope() != targetScope) return;
      if (_isTransientError(e)) {
        if (!_pendingMarkAllReadOps.contains(op)) {
          _pendingMarkAllReadOps.add(op);
          await _persistQueue(targetScope);
        }
        _notify();
        return;
      }
      _entries
        ..clear()
        ..addAll(prevEntries);
      _knownStates
        ..clear()
        ..addAll(prevStates);
      _serverReadByEntry
        ..clear()
        ..addAll(prevServerRead);
      _serverUnreadCounts
        ..clear()
        ..addAll(prevServerUnread);
      _unreadCounts
        ..clear()
        ..addAll(prevUnread);
      _feeds = prevFeeds;
      _notify();
      rethrow;
    }
  }

  /// Flushes queued offline state and mark-all-read operations to the Quark,
  /// merging reconciled server states back into local memory under #3719's
  /// conflict rule.
  Future<void> flushPending() {
    final existing = _flushing;
    if (existing != null) return existing;
    final run = _runFlush();
    _flushing = run;
    return run.whenComplete(() {
      if (identical(_flushing, run)) {
        _flushing = null;
      }
    });
  }

  Future<void> _runFlush() async {
    await ensureLoaded();
    while (!_disposed && hasPendingOperations) {
      final targetScope = _scope();
      final stateBatch = Map<int, FeedStateOp>.from(_pendingStateOps);
      final markBatch = List<FeedMarkAllReadOp>.from(_pendingMarkAllReadOps);

      if (stateBatch.isNotEmpty) {
        try {
          final result = await _reconcileEntryStates(
            stateBatch.values.toList(growable: false),
          );
          if (_disposed || _scope() != targetScope) return;

          for (final entry in stateBatch.entries) {
            final current = _pendingStateOps[entry.key];
            if (current == entry.value) {
              _pendingStateOps.remove(entry.key);
            }
          }
          await _persistQueue(targetScope);

          for (final serverState in result.states) {
            _recordServerState(serverState);
            final sent = stateBatch[serverState.entryId];
            final pending = _pendingStateOps[serverState.entryId];
            final effectiveRead =
                serverState.read ||
                (sent?.read == true) ||
                (pending?.read == true);
            final effectiveStarred =
                serverState.starred ||
                (sent?.starred == true) ||
                (pending?.starred == true);
            _applyLocalEntryMutation(
              entryId: serverState.entryId,
              feedId: serverState.feedId,
              read: effectiveRead,
              readAt: effectiveRead
                  ? (serverState.readAt ?? _now().toUtc())
                  : null,
              starred: effectiveStarred,
              updatedAt: serverState.updatedAt,
            );
          }
          _recomputeAllUnreadCounts();
          _notify();
        } catch (e) {
          if (_disposed || _scope() != targetScope) return;
          if (_isTransientError(e)) return;
          return;
        }
      }

      if (markBatch.isNotEmpty) {
        for (final op in markBatch) {
          if (_disposed || _scope() != targetScope) return;
          try {
            await _markAllRead(
              feedId: op.feedId,
              folder: op.folder,
              before: op.before,
            );
            if (_disposed || _scope() != targetScope) return;
            _pendingMarkAllReadOps.remove(op);
            _applyMarkAllReadLocally(
              op,
              _now().toUtc(),
              updateServerState: true,
            );
            await _persistQueue(targetScope);
            _recomputeAllUnreadCounts();
            _notify();
          } catch (e) {
            if (_disposed || _scope() != targetScope) return;
            if (e is ApiException &&
                (e.statusCode == 400 || e.statusCode == 404)) {
              // Stale reference (e.g., feed deleted while offline): drop it.
              _pendingMarkAllReadOps.remove(op);
              await _persistQueue(targetScope);
              _recomputeAllUnreadCounts();
              _notify();
              continue;
            }
            if (_isTransientError(e)) return;
            return;
          }
        }
      }

      if (_pendingStateOps.length == stateBatch.length &&
          _pendingMarkAllReadOps.length == markBatch.length) {
        break;
      }
    }
  }

  void _follow() {
    if (_disposed) return;
    _eventsSub ??= (_eventStream ?? EventsService.instance.events).listen(
      _onEvent,
    );
    _connectionsSub ??=
        (_connectionStream ?? EventsService.instance.connections).listen((_) {
          unawaited(_onConnected());
        });
  }

  Future<void> _onConnected() async {
    if (_disposed) return;
    await ensureLoaded();
    if (!_disposed && hasPendingOperations) {
      await flushPending();
    }
  }

  void _onEvent(FileEvent event) {
    if (_disposed) return;
    _syncScopeIfChanged();
    if (event.kind == 'resync') {
      unawaited(_onConnected());
      return;
    }
    if (event.kind != 'feed_state_changed') return;
    final raw = event.data;
    if (raw is! Map<String, dynamic>) return;

    final payload = FeedStateChangedEvent.fromJson(raw);
    final now = _now().toUtc();
    var changed = false;

    for (final item in payload.entries) {
      _serverReadByEntry[item.entryId] = item.read;
      final pending = _pendingStateOps[item.entryId];
      final effectiveRead = item.read || (pending?.read == true);
      final effectiveStarred = item.starred || (pending?.starred == true);
      _applyLocalEntryMutation(
        entryId: item.entryId,
        feedId: item.feedId,
        read: effectiveRead,
        readAt: effectiveRead
            ? (_entries[item.entryId]?.readAt ??
                  _knownStates[item.entryId]?.readAt ??
                  now)
            : null,
        starred: effectiveStarred,
        updatedAt: now,
      );
      changed = true;
    }

    if (payload.markAllRead) {
      _applyMarkAllReadLocally(
        FeedMarkAllReadOp(
          feedId: payload.feedId,
          folder: payload.folder,
          before: payload.before,
        ),
        now,
        updateServerState: true,
      );
      changed = true;
    }

    if (payload.unreadCounts.isNotEmpty) {
      for (final entry in payload.unreadCounts.entries) {
        _serverUnreadCounts[entry.key] = entry.value;
      }
      _recomputeAllUnreadCounts();
      changed = true;
    }

    if (changed) {
      _notify();
    }
  }

  void _recordServerState(FeedEntryState serverState) {
    final hadPrior = _serverReadByEntry.containsKey(serverState.entryId);
    final prevServerRead = _serverReadByEntry[serverState.entryId] ?? false;
    _serverReadByEntry[serverState.entryId] = serverState.read;
    if (!hadPrior || prevServerRead != serverState.read) {
      if (_serverUnreadCounts.containsKey(serverState.feedId)) {
        final cur = _serverUnreadCounts[serverState.feedId] ?? 0;
        _serverUnreadCounts[serverState.feedId] = serverState.read
            ? max(0, cur - 1)
            : cur + 1;
      }
    }
  }

  void _applyPendingOverlays() {
    final now = _now().toUtc();
    for (final op in _pendingStateOps.values) {
      final existingEntry = _entries[op.entryId];
      final existingState = _knownStates[op.entryId];
      final feedId = existingEntry?.feedId ?? existingState?.feedId;
      final baseRead = existingEntry?.read ?? existingState?.read ?? false;
      final baseReadAt = existingEntry?.readAt ?? existingState?.readAt;
      final baseStarred =
          existingEntry?.starred ?? existingState?.starred ?? false;

      final nextRead = baseRead || (op.read == true);
      final nextStarred = baseStarred || (op.starred == true);
      final nextReadAt = nextRead ? (baseReadAt ?? now) : null;

      _applyLocalEntryMutation(
        entryId: op.entryId,
        feedId: feedId,
        read: nextRead,
        readAt: nextReadAt,
        starred: nextStarred,
        updatedAt: now,
      );
    }
    for (final op in _pendingMarkAllReadOps) {
      _applyMarkAllReadLocally(op, now, updateServerState: false);
    }
    _recomputeAllUnreadCounts();
  }

  void _applyLocalEntryMutation({
    required int entryId,
    required int? feedId,
    required bool read,
    required DateTime? readAt,
    required bool starred,
    required DateTime updatedAt,
  }) {
    final prevEntry = _entries[entryId];
    final prevState = _knownStates[entryId];
    final hadPriorState = prevEntry != null || prevState != null;
    final prevRead = prevEntry?.read ?? prevState?.read ?? false;

    if (prevEntry != null) {
      _entries[entryId] = prevEntry.copyWith(
        read: read,
        readAt: readAt,
        clearReadAt: !read,
        starred: starred,
      );
    }
    if (feedId != null) {
      _entryFeedIds[entryId] = feedId;
      _knownStates[entryId] = FeedEntryState(
        entryId: entryId,
        feedId: feedId,
        read: read,
        readAt: read ? readAt : null,
        starred: starred,
        updatedAt: updatedAt,
      );
      if (hadPriorState && prevRead != read) {
        final cur = _unreadCounts[feedId] ?? _serverUnreadCounts[feedId] ?? 0;
        _unreadCounts[feedId] = read ? max(0, cur - 1) : cur + 1;
        _syncFeedListUnreadCounts();
      }
    }
  }

  void _applyMarkAllReadLocally(
    FeedMarkAllReadOp op,
    DateTime readAt, {
    required bool updateServerState,
  }) {
    final matchingFeedIds = _matchingFeedsForOp(op);

    final newlyMarkedServerByFeed = <int, int>{};
    final newlyMarkedLocalByFeed = <int, int>{};
    for (final entryId in _entries.keys.toList(growable: false)) {
      final entry = _entries[entryId]!;
      if (!matchingFeedIds.contains(entry.feedId)) continue;
      if (op.before != null && entry.effectiveTimestamp.isAfter(op.before!)) {
        continue;
      }
      if (updateServerState && _serverReadByEntry[entry.id] != true) {
        _serverReadByEntry[entry.id] = true;
        newlyMarkedServerByFeed[entry.feedId] =
            (newlyMarkedServerByFeed[entry.feedId] ?? 0) + 1;
      }
      if (!entry.read) {
        newlyMarkedLocalByFeed[entry.feedId] =
            (newlyMarkedLocalByFeed[entry.feedId] ?? 0) + 1;
        _entries[entryId] = entry.copyWith(read: true, readAt: readAt);
        _knownStates[entryId] = FeedEntryState(
          entryId: entry.id,
          feedId: entry.feedId,
          read: true,
          readAt: readAt,
          starred: entry.starred,
          updatedAt: readAt,
        );
      }
    }

    if (updateServerState) {
      if (op.before == null) {
        for (final id in matchingFeedIds) {
          _serverUnreadCounts[id] = 0;
        }
      } else {
        for (final MapEntry(key: feedId, value: delta)
            in newlyMarkedServerByFeed.entries) {
          if (_serverUnreadCounts.containsKey(feedId)) {
            _serverUnreadCounts[feedId] = max(
              0,
              (_serverUnreadCounts[feedId] ?? 0) - delta,
            );
          }
        }
      }
    }

    if (op.before == null) {
      for (final id in matchingFeedIds) {
        _unreadCounts[id] = 0;
      }
    } else {
      for (final MapEntry(key: feedId, value: delta)
          in newlyMarkedLocalByFeed.entries) {
        _unreadCounts[feedId] = max(0, (_unreadCounts[feedId] ?? 0) - delta);
      }
    }
    _syncFeedListUnreadCounts();
  }

  void _recomputeAllUnreadCounts() {
    if (_serverUnreadCounts.isEmpty) {
      _syncFeedListUnreadCounts();
      return;
    }
    for (final MapEntry(key: feedId, value: serverUnread)
        in _serverUnreadCounts.entries) {
      if (_pendingMarkAllReadOps.any(
        (op) => op.before == null && _matchingFeedsForOp(op).contains(feedId),
      )) {
        _unreadCounts[feedId] = 0;
        continue;
      }
      var adjusted = serverUnread;
      for (final op in _pendingStateOps.values) {
        final knownFeedId =
            _entries[op.entryId]?.feedId ??
            _knownStates[op.entryId]?.feedId ??
            _entryFeedIds[op.entryId];
        if (knownFeedId != feedId) continue;
        final serverRead = _serverReadByEntry[op.entryId] ?? false;
        if (op.read == true && !serverRead) {
          adjusted = max(0, adjusted - 1);
        }
      }
      for (final op in _pendingMarkAllReadOps) {
        if (op.before == null || !_matchingFeedsForOp(op).contains(feedId)) {
          continue;
        }
        for (final entry in _entries.values) {
          if (entry.feedId != feedId) continue;
          if (entry.effectiveTimestamp.isAfter(op.before!)) continue;
          final serverRead = _serverReadByEntry[entry.id] ?? false;
          final alreadyCountedInPending =
              _pendingStateOps[entry.id]?.read == true;
          if (!serverRead && !alreadyCountedInPending) {
            adjusted = max(0, adjusted - 1);
          }
        }
      }
      _unreadCounts[feedId] = adjusted;
    }
    _syncFeedListUnreadCounts();
  }

  Set<int> _matchingFeedsForOp(FeedMarkAllReadOp op) {
    final matchingFeedIds = <int>{};
    if (op.feedId != null) {
      if (op.folder == null ||
          _feeds.isEmpty ||
          _feeds.any((f) => f.id == op.feedId && f.folder == op.folder)) {
        matchingFeedIds.add(op.feedId!);
      }
      return matchingFeedIds;
    }
    if (op.folder != null) {
      for (final f in _feeds) {
        if (f.folder == op.folder) {
          matchingFeedIds.add(f.id);
        }
      }
      return matchingFeedIds;
    }
    for (final f in _feeds) {
      matchingFeedIds.add(f.id);
    }
    matchingFeedIds.addAll(_serverUnreadCounts.keys);
    matchingFeedIds.addAll(_unreadCounts.keys);
    for (final e in _entries.values) {
      matchingFeedIds.add(e.feedId);
    }
    return matchingFeedIds;
  }

  void _syncFeedListUnreadCounts() {
    if (_feeds.isEmpty) return;
    _feeds = [
      for (final f in _feeds) f.copyWith(unreadCount: _unreadCounts[f.id] ?? 0),
    ];
  }

  Future<void> _persistQueue(String targetScope) async {
    try {
      final prefs = await _loadPrefs();
      if (_disposed || _scope() != targetScope) return;
      final key = storageKeyForScope(targetScope);
      if (_pendingStateOps.isEmpty && _pendingMarkAllReadOps.isEmpty) {
        await prefs.remove(key);
        return;
      }
      await prefs.setString(
        key,
        jsonEncode({
          'stateOps': [for (final op in _pendingStateOps.values) op.toJson()],
          'markAllReadOps': [
            for (final op in _pendingMarkAllReadOps) op.toJson(),
          ],
          'entryFeeds': {
            for (final op in _pendingStateOps.values)
              '${op.entryId}':
                  ?(_entries[op.entryId]?.feedId ??
                  _knownStates[op.entryId]?.feedId ??
                  _entryFeedIds[op.entryId]),
          },
        }),
      );
    } catch (e) {
      debugPrint('feeds: failed to persist offline queue: $e');
    }
  }

  void _syncScopeIfChanged() {
    final current = _scope();
    if (_loadedScope != null && _loadedScope != current) {
      _resetMemoryForScope(current);
    }
  }

  void _resetMemoryForScope(String targetScope) {
    if (_loadedScope == targetScope) return;
    _loadedScope = null;
    _feeds = const [];
    _entries.clear();
    _knownStates.clear();
    _entryFeedIds.clear();
    _serverReadByEntry.clear();
    _serverUnreadCounts.clear();
    _unreadCounts.clear();
    _pendingStateOps.clear();
    _pendingMarkAllReadOps.clear();
  }

  static bool _isTransientError(Object error) {
    if (isQuarkUnreachableError(error)) return true;
    if (error is ApiException) {
      return error.statusCode == 408 ||
          error.statusCode == 429 ||
          error.statusCode >= 500;
    }
    return false;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _eventsSub?.cancel();
    _connectionsSub?.cancel();
    super.dispose();
  }
}
