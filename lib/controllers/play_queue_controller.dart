import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/play_queue_store.dart';
import 'package:quark/utils/music_queue_shuffle.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The music player's play queue (#2983, #3000): what played earlier, what
/// plays now, what was lined up by hand, and what comes next from the source
/// context (album, playlist, artist, genre, or library).
///
/// Every entry carries a unique local `entryId` so duplicate tracks stay
/// distinct across reordering, removal, and gapless playback handoff. Shuffle
/// uses a zero-repeat bag ([MusicQueueShuffleMode]) with artist spacing,
/// optional recency weighting ("Fewer repeats"), album-unit grouping,
/// remembered played-track order across off -> on toggles, and a pre-generated
/// boundary-guarded next cycle under Repeat all.
///
/// The queue lives on this device: every change is saved through injectable
/// store callbacks (defaulting to [PlayQueueStore]) under schema v2 with
/// backward-compatible v1 loading, tagged with a SHA-256 hash of the active
/// sign-in. Switching accounts or signing out drops everything and wipes the
/// saved copy at once.
class PlayQueueController extends ChangeNotifier {
  /// Creates an empty queue. [owner] names the account the app is signed in
  /// as, [random] shuffles, [persist] controls device-local persistence, and
  /// [loadStore], [saveStore], [clearStore], and [now] let tests inject fakes.
  PlayQueueController({
    String Function()? owner,
    Random? random,
    bool? persist,
    PlayQueueStoreLoad? loadStore,
    PlayQueueStoreSave? saveStore,
    PlayQueueStoreClear? clearStore,
    DateTime Function()? now,
  }) : _ownerOf = owner ?? _signedIn,
       _random = random ?? Random(),
       _persist = persist ?? (owner == null || saveStore != null),
       _loadStore = loadStore ?? PlayQueueStore.load,
       _saveStore = saveStore ?? PlayQueueStore.save,
       _clearStore = clearStore ?? PlayQueueStore.clear,
       _now = now ?? DateTime.now;

  /// The app's one queue, shared by the music pages and the player.
  static final instance = PlayQueueController();

  /// How many context tracks [upcoming] lists by default.
  static const upcomingLimit = 50;

  /// Maximum entries kept in session history in memory.
  static const historyLimit = 200;

  /// Maximum session history entries persisted locally across restarts.
  static const persistedHistoryLimit = 50;

  /// Maximum undo snapshots kept in memory.
  static const undoLimit = 10;

  /// Maximum tracks written when saving the queue as a playlist.
  static const maxSavedPlaylistTracks = 2000;

  /// Maximum tracks stored in the quota-safe fallback context window.
  static const fallbackContextLimit = 500;

  static const _schemaVersion = 2;

  static String _signedIn() {
    final settings = AppSettings.instance;
    return '${settings.activeHost}\n${settings.sessionToken}';
  }

  /// SHA-256 tag for [owner], exposed for persistence migration tests.
  @visibleForTesting
  static String ownerTagFor(String owner) => _tag(owner);

  static String _tag(String owner) =>
      sha256.convert(utf8.encode(owner)).toString();

  final String Function() _ownerOf;
  final Random _random;
  final bool _persist;
  final PlayQueueStoreLoad _loadStore;
  final PlayQueueStoreSave _saveStore;
  final PlayQueueStoreClear _clearStore;
  final DateTime Function() _now;

  String? _owner;
  int _nextEntryId = 1;
  int _contextId = 0;

  List<MusicTrack> _context = const [];
  List<MusicQueueEntry> _contextEntries = const [];

  /// The context's indices in play order: natural, or shuffled.
  List<int> _order = const [];

  /// Pre-generated next pass under Repeat all + Shuffle, kept stable for
  /// gapless prefetch (`upNext`).
  List<int>? _nextCycleOrder;

  /// Where in [_order] the context stands. May be `-1` when stepping back to a
  /// track from a previous context before `_order[0]`.
  int _position = 0;

  final List<MusicQueueEntry> _queued = [];
  MusicQueueEntry? _current;

  /// Whether [_current] came from [_queued] or an earlier context rather than
  /// `_context[_order[_position]]`.
  bool _fromQueue = false;

  MusicQueueShuffleMode _shuffleMode = MusicQueueShuffleMode.off;
  MusicQueueShuffleMode _lastActiveShuffleMode =
      MusicQueueShuffleMode.trueShuffle;
  MusicRepeatMode _repeat = MusicRepeatMode.off;
  MusicQueueSource? _source;

  /// Original context indices already heard during the current pass (Option R1).
  final Set<int> _playedContextIndices = {};

  /// Chronological session history (oldest first, most recent last).
  final List<MusicQueueHistoryEntry> _history = [];

  /// In-memory undo ring buffer (oldest first, most recent last).
  final List<MusicQueueSnapshot> _undoStack = [];

  /// Local play-history map used by [MusicQueueShuffleMode.fewerRepeats].
  Map<String, DateTime> _playHistory = const {};

  /// Saved local playback position for the current track, in milliseconds.
  int _resumePositionMs = 0;

  int _allocateEntryId() => _nextEntryId++;

  MusicQueueEntry _makeEntry(
    MusicTrack track, {
    required QueueOrigin origin,
    String? albumGroupId,
  }) => MusicQueueEntry(
    entryId: _allocateEntryId(),
    track: track,
    origin: origin,
    albumGroupId: albumGroupId,
  );

  /// Drops everything, the saved copy too, when the app is now signed in as
  /// someone else, and says whether it did.
  bool _checkOwner() {
    final owner = _ownerOf();
    if (owner == _owner) return false;
    final had = _owner != null;
    _owner = owner;
    _reset();
    if (had && _persist) unawaited(_clearStore());
    return had;
  }

  /// Drops the queue, as every read does, when the app is now signed in as
  /// someone else, and tells listeners. The player calls it the moment the
  /// sign-in changes, rather than waiting for the next read.
  void checkSignIn() {
    if (_checkOwner()) notifyListeners();
  }

  void _reset() {
    _contextId++;
    _context = const [];
    _contextEntries = const [];
    _order = const [];
    _nextCycleOrder = null;
    _position = 0;
    _queued.clear();
    _current = null;
    _fromQueue = false;
    _shuffleMode = MusicQueueShuffleMode.off;
    _lastActiveShuffleMode = MusicQueueShuffleMode.trueShuffle;
    _repeat = MusicRepeatMode.off;
    _source = null;
    _playedContextIndices.clear();
    _history.clear();
    _undoStack.clear();
    _resumePositionMs = 0;
  }

  void _recordUndoSnapshot() {
    _undoStack.add(
      MusicQueueSnapshot(
        context: _context,
        contextEntries: _contextEntries,
        contextId: _contextId,
        order: List<int>.unmodifiable(_order),
        nextCycleOrder: _nextCycleOrder == null
            ? null
            : List<int>.unmodifiable(_nextCycleOrder!),
        position: _position,
        queued: List<MusicQueueEntry>.unmodifiable(_queued),
        current: _current,
        fromQueue: _fromQueue,
        shuffleMode: _shuffleMode,
        lastActiveShuffleMode: _lastActiveShuffleMode,
        repeat: _repeat,
        source: _source,
        playedIndices: Set<int>.unmodifiable(_playedContextIndices),
        history: List<MusicQueueHistoryEntry>.unmodifiable(_history),
      ),
    );
    if (_undoStack.length > undoLimit) {
      _undoStack.removeRange(0, _undoStack.length - undoLimit);
    }
  }

  void _pushHistory(MusicQueueEntry? outgoing) {
    if (outgoing == null) return;
    final anchorTrackIdx =
        _order.isNotEmpty && _position >= 0 && _position < _order.length
        ? _order[_position]
        : null;
    _history.add(
      MusicQueueHistoryEntry(
        entry: outgoing,
        contextPosition: _position,
        contextTrackIndex: anchorTrackIdx,
        contextId: _contextId,
      ),
    );
    if (_history.length > historyLimit) {
      _history.removeRange(0, _history.length - historyLimit);
    }
  }

  List<int> _ensureNextCycleOrder() {
    final existing = _nextCycleOrder;
    if (existing != null && existing.length == _context.length) {
      return existing;
    }
    if (_context.isEmpty || _order.isEmpty) return const [];
    final built = buildNextCycleOrder(
      tracks: _context,
      previousLastIndex: _order.last,
      mode: _shuffleMode,
      random: _random,
      lastPlayedByTrack: _playHistory,
      now: _now(),
    );
    _nextCycleOrder = built;
    return built;
  }

  /// Reads back the queue saved under the account the app is signed in as,
  /// when nothing has been played yet. Supports both schema v2 and legacy v1.
  /// A queue saved under another sign-in is deleted.
  Future<void> restore() async {
    if (!_persist) return;
    final saved = await _loadStore();
    _checkOwner();
    final tag = _tag(_owner!);
    final state = saved.state;
    final context = saved.context;
    if (state == null || state['owner'] != tag || context?['owner'] != tag) {
      if (state != null || context != null) await _clearStore();
      return;
    }
    if (_current != null) return;
    try {
      final rawContextTracks = context!['tracks'] as List<dynamic>;
      final contextTracks = [
        for (final raw in rawContextTracks) decodeCompactMusicTrack(raw),
      ];
      final order = [
        for (final i in context['order'] as List<dynamic>) (i as num).toInt(),
      ];
      final position =
          (context['position'] as num?)?.toInt() ??
          (state['position'] as num).toInt();
      final fromQueue = state['fromQueue'] == true;
      if (order.any((i) => i < 0 || i >= contextTracks.length) ||
          (order.isNotEmpty &&
              (position < (fromQueue ? -1 : 0) || position >= order.length))) {
        throw const FormatException('play queue out of range');
      }

      final contextEntries = [
        for (final t in contextTracks)
          _makeEntry(t, origin: QueueOrigin.context),
      ];

      final MusicQueueEntry? current;
      if (fromQueue || order.isEmpty) {
        final rawCurrent = state['current'];
        current = rawCurrent is Map<String, dynamic>
            ? MusicQueueEntry.fromJson(
                rawCurrent,
                nextEntryId: _allocateEntryId,
                defaultOrigin: fromQueue
                    ? QueueOrigin.manual
                    : QueueOrigin.context,
              )
            : null;
      } else {
        current = contextEntries[order[position]];
      }

      final queued = [
        for (final raw in (state['queued'] as List<dynamic>? ?? const []))
          MusicQueueEntry.fromJson(
            raw as Map<String, dynamic>,
            nextEntryId: _allocateEntryId,
            defaultOrigin: QueueOrigin.manual,
          ),
      ];

      final shuffleMode =
          MusicQueueShuffleMode.values.asNameMap()[state['shuffleMode']] ??
          (state['shuffle'] == true
              ? MusicQueueShuffleMode.trueShuffle
              : MusicQueueShuffleMode.off);
      final lastActive =
          MusicQueueShuffleMode.values
              .asNameMap()[state['lastActiveShuffleMode']] ??
          (shuffleMode.isOn ? shuffleMode : MusicQueueShuffleMode.trueShuffle);

      final repeat =
          MusicRepeatMode.values.asNameMap()[state['repeat']] ??
          MusicRepeatMode.off;

      final source = MusicQueueSource.fromJson(state['source']);

      final playedRaw = state['playedIndices'] as List<dynamic>?;
      final played = <int>{};
      if (playedRaw != null) {
        for (final idx in playedRaw) {
          final i = (idx as num).toInt();
          if (i >= 0 && i < contextTracks.length) played.add(i);
        }
      } else if (!fromQueue && order.isNotEmpty && position >= 0) {
        played.add(order[position]);
      }

      final historyRaw = state['history'] as List<dynamic>? ?? const [];
      final restoredHistory = <MusicQueueHistoryEntry>[];
      final nextCtxId = _contextId + 1;
      for (final raw in historyRaw) {
        if (raw is Map<String, dynamic>) {
          final item = MusicQueueHistoryEntry.fromJson(
            raw,
            nextEntryId: _allocateEntryId,
          );
          restoredHistory.add(
            MusicQueueHistoryEntry(
              entry: item.entry,
              contextPosition: item.contextPosition,
              contextTrackIndex: item.contextTrackIndex,
              contextId: nextCtxId,
            ),
          );
        }
      }

      List<int>? nextCycle;
      final nextCycleRaw = state['nextCycleOrder'] as List<dynamic>?;
      if (nextCycleRaw != null && nextCycleRaw.length == contextTracks.length) {
        final parsed = [for (final i in nextCycleRaw) (i as num).toInt()];
        if (!parsed.any((i) => i < 0 || i >= contextTracks.length)) {
          nextCycle = parsed;
        }
      }

      final resumeMs = max(
        0,
        (state['resumePositionMs'] as num?)?.toInt() ?? 0,
      );

      _contextId = nextCtxId;
      _context = List.unmodifiable(contextTracks);
      _contextEntries = List.unmodifiable(contextEntries);
      _order = order;
      _nextCycleOrder = nextCycle;
      _position = position;
      _queued
        ..clear()
        ..addAll(queued);
      _current = current;
      _fromQueue = fromQueue;
      _shuffleMode = shuffleMode;
      _lastActiveShuffleMode = lastActive.isOn
          ? lastActive
          : MusicQueueShuffleMode.trueShuffle;
      _repeat = repeat;
      _source = source;
      _playedContextIndices
        ..clear()
        ..addAll(played);
      _history
        ..clear()
        ..addAll(restoredHistory);
      _undoStack.clear();
      _resumePositionMs = resumeMs;
    } on Object catch (e) {
      debugPrint('[play_queue_controller.dart] unreadable saved queue: $e');
      _reset();
      await _clearStore();
      return;
    }
    notifyListeners();
  }

  Map<String, Object?> _buildContextPayload(String tag) => {
    'v': _schemaVersion,
    'owner': tag,
    'tracks': [for (final track in _context) encodeCompactMusicTrack(track)],
    'order': _order,
  };

  Map<String, Object?>? _buildFallbackContextPayload(String tag) {
    if (_context.length <= fallbackContextLimit || _order.isEmpty) return null;
    final start = _position.clamp(0, _order.length - 1);
    final slice = _order.skip(start).take(fallbackContextLimit).toList();
    return {
      'v': _schemaVersion,
      'owner': tag,
      'position': 0,
      'tracks': [
        for (final idx in slice) encodeCompactMusicTrack(_context[idx]),
      ],
      'order': List<int>.generate(slice.length, (i) => i),
    };
  }

  /// Tells listeners the queue changed, and saves it: its [context] too when
  /// that changed.
  void _changed({bool context = false, bool resetResume = false}) {
    if (resetResume) _resumePositionMs = 0;
    notifyListeners();
    if (!_persist) return;
    final tag = _tag(_owner!);
    final historyToSave = _history.length <= persistedHistoryLimit
        ? _history
        : _history.sublist(_history.length - persistedHistoryLimit);
    unawaited(
      _saveStore(
        {
          'v': _schemaVersion,
          'owner': tag,
          'position': _position,
          'fromQueue': _fromQueue,
          'current': _current?.toJson(),
          'queued': [for (final entry in _queued) entry.toJson()],
          'shuffle': _shuffleMode.isOn,
          'shuffleMode': _shuffleMode.name,
          'lastActiveShuffleMode': _lastActiveShuffleMode.name,
          'repeat': _repeat.name,
          if (_source != null) 'source': _source!.toJson(),
          'playedIndices': _playedContextIndices.toList(),
          'history': [for (final h in historyToSave) h.toJson()],
          if (_nextCycleOrder != null) 'nextCycleOrder': _nextCycleOrder,
          if (_resumePositionMs > 0) 'resumePositionMs': _resumePositionMs,
        },
        context: context ? _buildContextPayload(tag) : null,
        fallbackContext: context ? _buildFallbackContextPayload(tag) : null,
      ),
    );
  }

  /// Empties the queue: nothing plays, nothing is queued, and the saved
  /// copy is cleared. Shuffle and repeat stay as they are.
  void clear() {
    _checkOwner();
    final shuffleMode = _shuffleMode;
    final lastActive = _lastActiveShuffleMode;
    final repeat = _repeat;
    _reset();
    _shuffleMode = shuffleMode;
    _lastActiveShuffleMode = lastActive;
    _repeat = repeat;
    _changed(context: true, resetResume: true);
  }

  /// The active queue entry, or null before anything has played.
  MusicQueueEntry? get currentEntry {
    _checkOwner();
    return _current;
  }

  /// The track playing, or null before anything has.
  MusicTrack? get current {
    _checkOwner();
    return _current?.track;
  }

  /// Where the current context tracks came from (album, playlist, library, …).
  MusicQueueSource? get source {
    _checkOwner();
    return _source;
  }

  /// Current shuffle mode.
  MusicQueueShuffleMode get shuffleMode {
    _checkOwner();
    return _shuffleMode;
  }

  /// Whether any shuffle mode is active.
  bool get shuffle {
    _checkOwner();
    return _shuffleMode.isOn;
  }

  /// What happens at the end of a track.
  MusicRepeatMode get repeat {
    _checkOwner();
    return _repeat;
  }

  /// Whether at least one recent queue edit can be undone.
  bool get canUndo {
    _checkOwner();
    return _undoStack.isNotEmpty;
  }

  /// Local saved playback position for the current track, in milliseconds.
  int get resumePositionMs {
    _checkOwner();
    return _resumePositionMs;
  }

  /// Updates the locally persisted playback position for the current track
  /// without emitting an undo snapshot.
  void setResumePositionMs(int positionMs, {bool persistNow = true}) {
    _checkOwner();
    final clamped = positionMs < 0 ? 0 : positionMs;
    if (clamped == _resumePositionMs) return;
    _resumePositionMs = clamped;
    if (persistNow) {
      _changed();
    } else {
      notifyListeners();
    }
  }

  /// Entries queued by hand, in the exact order they will play.
  List<MusicQueueEntry> get queuedEntries {
    _checkOwner();
    return List.unmodifiable(_queued);
  }

  /// The tracks queued by hand, in the order they will play.
  List<MusicTrack> get queued {
    _checkOwner();
    return List.unmodifiable([for (final e in _queued) e.track]);
  }

  /// Chronological session history entries (oldest first, most recent last).
  List<MusicQueueHistoryEntry> get historyEntries {
    _checkOwner();
    return List.unmodifiable(_history);
  }

  /// Session history tracks ordered most-recent first for display in the
  /// queue sheet ("Played earlier").
  List<MusicTrack> get recentHistory {
    _checkOwner();
    return List.unmodifiable([
      for (var i = _history.length - 1; i >= 0; i--) _history[i].entry.track,
    ]);
  }

  /// Up to [limit] context entries still to play after [queued], in play
  /// order. Under Repeat all it wraps round (using the pre-generated next
  /// shuffled bag when shuffle is active).
  List<MusicQueueEntry> upcomingEntries({int limit = upcomingLimit}) {
    _checkOwner();
    if (_order.isEmpty || limit <= 0) return const [];
    final rest = _order.skip(_position + 1);
    final Iterable<int> indices;
    if (_repeat == MusicRepeatMode.all) {
      if (_shuffleMode.isOn) {
        indices = rest.followedBy(_ensureNextCycleOrder());
      } else {
        final wrapCount = _position < 0 ? 0 : _position + (_fromQueue ? 1 : 0);
        indices = rest.followedBy(_order.take(wrapCount));
      }
    } else {
      indices = rest;
    }
    return [for (final i in indices.take(limit)) _contextEntries[i]];
  }

  /// Up to [limit] context tracks still to play after [queued], in play order.
  List<MusicTrack> upcoming({int limit = upcomingLimit}) => [
    for (final e in upcomingEntries(limit: limit)) e.track,
  ];

  /// Returns `[current, ...queued, ...upcoming]` up to [limit] for saving the
  /// queue as a playlist, plus whether any tracks were truncated.
  ({List<MusicTrack> tracks, bool truncated}) snapshotForPlaylist({
    int limit = maxSavedPlaylistTracks,
  }) {
    _checkOwner();
    final all = <MusicTrack>[
      if (_current != null) _current!.track,
      for (final e in _queued) e.track,
    ];
    if (_order.isNotEmpty) {
      for (final idx in _order.skip(_position + 1)) {
        all.add(_context[idx]);
      }
    }
    if (all.length > limit) {
      return (tracks: all.sublist(0, limit), truncated: true);
    }
    return (tracks: all, truncated: false);
  }

  /// The entry `next(ended: true)` would move to, without moving to it.
  MusicQueueEntry? get upNextEntry {
    _checkOwner();
    if (_repeat == MusicRepeatMode.one) return _current;
    if (_queued.isNotEmpty) return _queued.first;
    if (_position + 1 < _order.length) {
      return _contextEntries[_order[_position + 1]];
    }
    if (_repeat == MusicRepeatMode.all && _order.isNotEmpty) {
      final firstIndex = _shuffleMode.isOn
          ? _ensureNextCycleOrder().first
          : _order.first;
      return _contextEntries[firstIndex];
    }
    return null;
  }

  /// The track `next(ended: true)` would return, without moving to it: what
  /// plays when [current] ends by itself, null when nothing does. The music
  /// player queues it in its engine, to play without a gap (#4804).
  MusicTrack? get upNext => upNextEntry?.track;

  /// Whether [next] has a track to move to.
  bool get hasNext {
    _checkOwner();
    return _queued.isNotEmpty ||
        _position + 1 < _order.length ||
        (_repeat == MusicRepeatMode.all && _order.isNotEmpty);
  }

  /// Whether [previous] has a track to step back to.
  bool get hasPrevious {
    _checkOwner();
    if (_history.isNotEmpty) return true;
    if (_order.isEmpty) return false;
    if (_fromQueue) return _position >= 0 && _position < _order.length;
    return _position > 0 ||
        (_repeat == MusicRepeatMode.all && _order.length > 1);
  }

  /// Whether transitioning from [a] to [b] stays inside one contiguous album
  /// (#3000, #4765): true when both share a non-empty `albumKey` and either
  /// share a non-null `albumGroupId` (queued together as an album) or come
  /// from the context in sequential or album-shuffle mode.
  bool isConsecutiveAlbumTransition(MusicQueueEntry? a, MusicQueueEntry? b) {
    if (a == null || b == null) return false;
    final album = a.track.albumKey;
    if (album.isEmpty || album != b.track.albumKey) return false;
    if (a.albumGroupId != null && a.albumGroupId == b.albumGroupId) {
      return true;
    }
    if (a.origin == QueueOrigin.context &&
        b.origin == QueueOrigin.context &&
        (_shuffleMode == MusicQueueShuffleMode.off ||
            _shuffleMode == MusicQueueShuffleMode.album)) {
      return true;
    }
    return false;
  }

  /// Whether [current] is playing as part of its album (#4765, #3000): true
  /// for albums played in order, albums played inside Album shuffle, and
  /// albums queued together via [playAllNext] / [addAllToQueue], while track
  /// shuffle and individually hand-queued songs return false.
  bool get playingAlbum {
    _checkOwner();
    final cur = _current;
    if (cur == null || cur.track.albumKey.isEmpty) return false;

    final MusicQueueEntry? prev;
    if (cur.origin == QueueOrigin.manual) {
      prev = _history.isNotEmpty ? _history.last.entry : null;
    } else {
      prev = _position > 0 && _position - 1 < _order.length
          ? _contextEntries[_order[_position - 1]]
          : null;
    }

    final MusicQueueEntry? next;
    if (_queued.isNotEmpty) {
      next = _queued.first;
    } else if (_position + 1 < _order.length) {
      next = _contextEntries[_order[_position + 1]];
    } else {
      next = null;
    }

    return isConsecutiveAlbumTransition(prev, cur) ||
        isConsecutiveAlbumTransition(cur, next);
  }

  /// Whether [current] is the file at [relPath] on drive [serial] (empty for
  /// the internal one).
  bool isCurrent(String relPath, String serial) {
    final track = current;
    return track != null && track.relPath == relPath && track.serial == serial;
  }

  /// Points every place the file at [relPath] on drive [serial] sits in
  /// the queue (playing, context, manual queue, session history) at
  /// [newRelPath], where it has been renamed to (#4930), so it plays on from
  /// there.
  void renamed({
    required String serial,
    required String relPath,
    required String newRelPath,
  }) {
    _checkOwner();
    MusicTrack follow(MusicTrack track) =>
        track.relPath == relPath && track.serial == serial
        ? track.movedTo(newRelPath)
        : track;
    MusicQueueEntry followEntry(MusicQueueEntry entry) {
      final moved = follow(entry.track);
      return identical(moved, entry.track) ? entry : entry.copyWithTrack(moved);
    }

    _context = List.unmodifiable(_context.map(follow));
    _contextEntries = List.unmodifiable(_contextEntries.map(followEntry));
    for (var i = 0; i < _queued.length; i++) {
      _queued[i] = followEntry(_queued[i]);
    }
    for (var i = 0; i < _history.length; i++) {
      final h = _history[i];
      final updated = followEntry(h.entry);
      if (!identical(updated, h.entry)) {
        _history[i] = h.copyWithEntry(updated);
      }
    }
    final cur = _current;
    if (cur != null) _current = followEntry(cur);
    _changed(context: true);
  }

  /// Plays [tracks] from [track] (or exact [startIndex] when provided, to
  /// disambiguate duplicate tracks in a playlist). Replaces the source
  /// context, pushes any previous current track to session history, records an
  /// undo snapshot, and keeps hand-queued tracks intact. A [track] not among
  /// [tracks] plays alone.
  void playFrom(
    List<MusicTrack> tracks,
    MusicTrack track, {
    int? startIndex,
    MusicQueueSource? source,
    MusicQueueShuffleMode? shuffleMode,
  }) {
    _checkOwner();
    if (_current != null || _context.isNotEmpty || _queued.isNotEmpty) {
      _recordUndoSnapshot();
    }
    _pushHistory(_current);

    final int index;
    if (startIndex != null && startIndex >= 0 && startIndex < tracks.length) {
      index = startIndex;
    } else {
      index = tracks.indexOf(track);
    }

    final resolvedTracks = index < 0 ? [track] : tracks;
    final start = index < 0 ? 0 : index;

    if (shuffleMode != null) {
      _shuffleMode = shuffleMode;
      if (shuffleMode.isOn) _lastActiveShuffleMode = shuffleMode;
    }

    _contextId++;
    _context = List.unmodifiable(resolvedTracks);
    _contextEntries = List.unmodifiable([
      for (final t in _context) _makeEntry(t, origin: QueueOrigin.context),
    ]);
    _source = source;
    _playedContextIndices
      ..clear()
      ..add(start);
    _nextCycleOrder = null;

    if (_shuffleMode.isOn) {
      _order = buildShuffledOrder(
        tracks: _context,
        anchorIndex: start,
        mode: _shuffleMode,
        random: _random,
        lastPlayedByTrack: _playHistory,
        now: _now(),
      );
      _position = 0;
    } else {
      _order = List<int>.generate(_context.length, (i) => i);
      _position = start;
    }

    _current = _contextEntries[_order[_position]];
    _fromQueue = false;
    _changed(context: true, resetResume: true);
  }

  /// Plays [tracks] from [startIndex]. Safe no-op when [tracks] is empty.
  void playList(
    List<MusicTrack> tracks, {
    int startIndex = 0,
    MusicQueueSource? source,
    MusicQueueShuffleMode? shuffleMode,
  }) {
    if (tracks.isEmpty) return;
    final idx = startIndex.clamp(0, tracks.length - 1);
    playFrom(
      tracks,
      tracks[idx],
      startIndex: idx,
      source: source,
      shuffleMode: shuffleMode,
    );
  }

  /// Plays [track] alone, such as an audio file opened from Files.
  void playOne(MusicTrack track, {MusicQueueSource? source}) =>
      playFrom(const [], track, source: source);

  /// Plays [tracks] strictly in order from [startAt], turning shuffle off and
  /// clearing hand-queued tracks, as an audiobook's chapters play (#4932).
  void playOrdered(
    List<MusicTrack> tracks, {
    int startAt = 0,
    MusicQueueSource? source,
  }) {
    _checkOwner();
    if (tracks.isEmpty) return;
    final index = startAt.clamp(0, tracks.length - 1);
    _shuffleMode = MusicQueueShuffleMode.off;
    _queued.clear();
    _contextId++;
    _context = List.unmodifiable(tracks);
    _contextEntries = List.unmodifiable([
      for (final t in _context) _makeEntry(t, origin: QueueOrigin.context),
    ]);
    _source = source;
    _order = List<int>.generate(_context.length, (i) => i);
    _nextCycleOrder = null;
    _position = index;
    _playedContextIndices
      ..clear()
      ..add(index);
    _current = _contextEntries[index];
    _fromQueue = false;
    _changed(context: true, resetResume: true);
  }

  /// Jumps directly to context track [index] in deterministic order and
  /// returns it, or null when [index] is out of range.
  MusicTrack? jumpToContext(int index) {
    _checkOwner();
    if (index < 0 || index >= _context.length) return null;
    _pushHistory(_current);
    _shuffleMode = MusicQueueShuffleMode.off;
    _order = List<int>.generate(_context.length, (i) => i);
    _nextCycleOrder = null;
    _position = index;
    _playedContextIndices.add(index);
    _current = _contextEntries[index];
    _fromQueue = false;
    _changed(context: true, resetResume: true);
    return _current!.track;
  }

  /// Moves on to the next track and returns it: the first queued, else the
  /// context's next, else, with repeat all, the start of the next pass (a
  /// freshly shuffled boundary-guarded bag when shuffle is on). Null at the
  /// end of a queue that does not repeat, which leaves [current] as it is.
  /// When the track [ended] by itself and repeat is one, it is the same track
  /// again; pressing next skips it while keeping repeat one.
  MusicTrack? next({bool ended = false}) {
    _checkOwner();
    if (ended && _repeat == MusicRepeatMode.one) return _current?.track;
    if (_queued.isNotEmpty) {
      _pushHistory(_current);
      _current = _queued.removeAt(0);
      _fromQueue = true;
      _changed(resetResume: true);
      return _current!.track;
    }
    if (_order.isEmpty) return null;
    if (_position + 1 < _order.length) {
      _pushHistory(_current);
      _position++;
      _fromQueue = false;
      _current = _contextEntries[_order[_position]];
      _playedContextIndices.add(_order[_position]);
      _changed(resetResume: true);
      return _current!.track;
    }
    if (_repeat == MusicRepeatMode.all) {
      _pushHistory(_current);
      if (_shuffleMode.isOn) {
        _order = List<int>.of(_ensureNextCycleOrder());
        _nextCycleOrder = null;
        _playedContextIndices.clear();
        _position = 0;
        _fromQueue = false;
        _current = _contextEntries[_order[0]];
        _playedContextIndices.add(_order[0]);
        _changed(context: true, resetResume: true);
        return _current!.track;
      }
      _position = 0;
      _fromQueue = false;
      _current = _contextEntries[_order[0]];
      _playedContextIndices.add(_order[0]);
      _changed(resetResume: true);
      return _current!.track;
    }
    return null;
  }

  /// Goes back a track and returns it: pops session history first (pushing an
  /// outgoing manual-queue track back to the front of [queued] so Next replays
  /// it), falling back to `_position - 1` (or wrapping to `_order.last` under
  /// Repeat all) when history is empty. Returns null at the start of a
  /// non-repeating queue.
  MusicTrack? previous() {
    _checkOwner();
    if (_history.isNotEmpty) {
      final prev = _history.removeLast();
      final outgoing = _current;
      if (outgoing != null && outgoing.origin == QueueOrigin.manual) {
        _queued.insert(0, outgoing);
      }
      _current = prev.entry;
      if (prev.contextId == _contextId && _order.isNotEmpty) {
        final trackIdx = prev.contextTrackIndex;
        final inOrder = trackIdx == null ? -1 : _order.indexOf(trackIdx);
        if (inOrder >= 0) {
          _position = inOrder;
        } else {
          _position = prev.contextPosition.clamp(-1, _order.length - 1);
        }
        _fromQueue = prev.entry.origin == QueueOrigin.manual;
      } else {
        if (outgoing != null &&
            outgoing.origin == QueueOrigin.context &&
            _position == 0) {
          _position = -1;
        }
        _fromQueue = true;
      }
      _changed(resetResume: true);
      return _current!.track;
    }

    if (_order.isEmpty) return null;
    if (_fromQueue) {
      final outgoing = _current;
      if (outgoing != null && outgoing.origin == QueueOrigin.manual) {
        _queued.insert(0, outgoing);
      }
      if (_position < 0 || _position >= _order.length) return null;
      _fromQueue = false;
      _current = _contextEntries[_order[_position]];
      _changed(resetResume: true);
      return _current!.track;
    }

    if (_position > 0) {
      _position--;
    } else if (_repeat == MusicRepeatMode.all && _order.length > 1) {
      _position = _order.length - 1;
    } else {
      return null;
    }
    _fromQueue = false;
    _current = _contextEntries[_order[_position]];
    _changed(resetResume: true);
    return _current!.track;
  }

  /// Supplies the user's play-history recency map (`musicTrackHistoryKey` ->
  /// `lastPlayedAt`) for [MusicQueueShuffleMode.fewerRepeats]. If Fewer
  /// repeats is already active, rebuilds the remaining order immediately.
  void setPlayHistory(Map<String, DateTime> playHistory) {
    _checkOwner();
    _playHistory = Map<String, DateTime>.unmodifiable(playHistory);
    if (_shuffleMode == MusicQueueShuffleMode.fewerRepeats &&
        _order.isNotEmpty) {
      _rebuildShuffleOrder();
      _changed(context: true);
    }
  }

  /// Switches to [mode], optionally updating [playHistory] for Fewer repeats.
  ///
  /// Turning shuffle off restores natural order `[0..N-1]` anchored on the
  /// current context track (preserving `_playedContextIndices` so toggling
  /// back on puts unplayed tracks first).
  void setShuffleMode(
    MusicQueueShuffleMode mode, {
    Map<String, DateTime>? playHistory,
  }) {
    _checkOwner();
    if (playHistory != null) {
      _playHistory = Map<String, DateTime>.unmodifiable(playHistory);
    }
    if (mode == _shuffleMode && playHistory == null) return;
    _shuffleMode = mode;
    if (mode.isOn) _lastActiveShuffleMode = mode;
    _rebuildShuffleOrder();
    _changed(context: true);
  }

  /// Turns shuffle off when active, or turns on the last active shuffle mode
  /// (defaulting to [MusicQueueShuffleMode.trueShuffle]).
  void toggleShuffle() {
    _checkOwner();
    setShuffleMode(
      _shuffleMode.isOn ? MusicQueueShuffleMode.off : _lastActiveShuffleMode,
    );
  }

  /// Explicitly deals a fresh shuffle bag for the current context, forgetting
  /// which earlier tracks had already played in this pass (except the current
  /// track). No-op when shuffle is off or context is empty.
  void reshuffle() {
    _checkOwner();
    if (!_shuffleMode.isOn || _order.isEmpty) return;
    final anchor = _anchorContextIndex();
    _playedContextIndices
      ..clear()
      ..add(anchor);
    _nextCycleOrder = null;
    _order = buildShuffledOrder(
      tracks: _context,
      anchorIndex: anchor,
      mode: _shuffleMode,
      random: _random,
      lastPlayedByTrack: _playHistory,
      now: _now(),
    );
    _position = 0;
    _changed(context: true);
  }

  int _anchorContextIndex() {
    if (_order.isEmpty) return 0;
    if (_position >= 0 && _position < _order.length) return _order[_position];
    return _order.first;
  }

  void _rebuildShuffleOrder() {
    _nextCycleOrder = null;
    if (_order.isEmpty) return;
    final at = _anchorContextIndex();
    if (_shuffleMode.isOn) {
      _order = buildShuffledOrder(
        tracks: _context,
        anchorIndex: at,
        mode: _shuffleMode,
        random: _random,
        playedIndices: _playedContextIndices,
        lastPlayedByTrack: _playHistory,
        now: _now(),
      );
      _position = _position < 0 ? -1 : 0;
    } else {
      _order = List<int>.generate(_context.length, (i) => i);
      _position = _position < 0 ? -1 : at;
    }
  }

  /// Moves [repeat] on: off, all, one, off.
  void cycleRepeat() {
    _checkOwner();
    _repeat = _repeat.next;
    if (_repeat != MusicRepeatMode.all) {
      _nextCycleOrder = null;
    }
    _changed();
  }

  /// Queues [track] to play straight after the one playing (LIFO). If nothing
  /// is playing yet, starts with [track] immediately.
  void playNext(MusicTrack track, {String? albumGroupId}) {
    _checkOwner();
    _recordUndoSnapshot();
    final entry = _makeEntry(
      track,
      origin: QueueOrigin.manual,
      albumGroupId: albumGroupId,
    );
    if (_current == null) {
      _current = entry;
      _fromQueue = true;
      _changed(resetResume: true);
      return;
    }
    _queued.insert(0, entry);
    _changed();
  }

  /// Queues [track] after everything already queued by hand (FIFO). If nothing
  /// is playing yet, starts with [track] immediately.
  void addToQueue(MusicTrack track, {String? albumGroupId}) {
    _checkOwner();
    _recordUndoSnapshot();
    final entry = _makeEntry(
      track,
      origin: QueueOrigin.manual,
      albumGroupId: albumGroupId,
    );
    if (_current == null) {
      _current = entry;
      _fromQueue = true;
      _changed(resetResume: true);
      return;
    }
    _queued.add(entry);
    _changed();
  }

  /// Inserts [tracks] in their internal order at the front of [queued] in one
  /// atomic change (for "Play album next" / "Play playlist next").
  void playAllNext(List<MusicTrack> tracks, {String? albumGroupId}) {
    _checkOwner();
    if (tracks.isEmpty) return;
    _recordUndoSnapshot();
    final entries = [
      for (final t in tracks)
        _makeEntry(t, origin: QueueOrigin.manual, albumGroupId: albumGroupId),
    ];
    if (_current == null) {
      _current = entries.first;
      _fromQueue = true;
      if (entries.length > 1) _queued.insertAll(0, entries.sublist(1));
      _changed(resetResume: true);
      return;
    }
    _queued.insertAll(0, entries);
    _changed();
  }

  /// Appends [tracks] in order to the tail of [queued] in one atomic change
  /// (for "Add album to queue" / "Add playlist to queue").
  void addAllToQueue(List<MusicTrack> tracks, {String? albumGroupId}) {
    _checkOwner();
    if (tracks.isEmpty) return;
    _recordUndoSnapshot();
    final entries = [
      for (final t in tracks)
        _makeEntry(t, origin: QueueOrigin.manual, albumGroupId: albumGroupId),
    ];
    if (_current == null) {
      _current = entries.first;
      _fromQueue = true;
      if (entries.length > 1) _queued.addAll(entries.sublist(1));
      _changed(resetResume: true);
      return;
    }
    _queued.addAll(entries);
    _changed();
  }

  /// Takes the track at [index] in [queued] out of the queue.
  void removeQueued(int index) {
    _checkOwner();
    if (index < 0 || index >= _queued.length) return;
    _recordUndoSnapshot();
    _queued.removeAt(index);
    _changed();
  }

  /// Empties [queued]. The active track and source context play on.
  void clearQueue() {
    _checkOwner();
    if (_queued.isNotEmpty) {
      _recordUndoSnapshot();
      _queued.clear();
    }
    _changed();
  }

  /// Moves the manual-queue track at [oldIndex] to post-removal destination
  /// [newIndex] (matching `ReorderableListView.onReorderItem`).
  void reorderQueued(int oldIndex, int newIndex) {
    _checkOwner();
    if (oldIndex < 0 ||
        oldIndex >= _queued.length ||
        newIndex < 0 ||
        newIndex >= _queued.length ||
        oldIndex == newIndex) {
      return;
    }
    _recordUndoSnapshot();
    final moved = _queued.removeAt(oldIndex);
    _queued.insert(newIndex, moved);
    _changed();
  }

  /// Promotes the track at [upcomingIndex] in [upcoming] into [queued] at
  /// [queuedIndex] (defaulting to the end of [queued]) and removes it from the
  /// remaining upcoming order so it does not play twice.
  void promoteUpcomingToQueued(int upcomingIndex, {int? queuedIndex}) {
    _checkOwner();
    if (upcomingIndex < 0 || _order.isEmpty) return;
    final remainingCount = _order.length - (_position + 1);
    final insertAt = (queuedIndex ?? _queued.length).clamp(0, _queued.length);

    if (upcomingIndex < remainingCount) {
      final orderIdx = _position + 1 + upcomingIndex;
      final trackIdx = _order[orderIdx];
      _recordUndoSnapshot();
      _order = List<int>.of(_order)..removeAt(orderIdx);
      _nextCycleOrder = null;
      _queued.insert(
        insertAt,
        _makeEntry(_context[trackIdx], origin: QueueOrigin.manual),
      );
      _changed(context: true);
      return;
    }

    if (_repeat == MusicRepeatMode.all) {
      final wrappedOffset = upcomingIndex - remainingCount;
      if (_shuffleMode.isOn) {
        final nextCycle = _ensureNextCycleOrder();
        if (wrappedOffset >= nextCycle.length) return;
        final trackIdx = nextCycle[wrappedOffset];
        _recordUndoSnapshot();
        _nextCycleOrder = List<int>.of(nextCycle)..removeAt(wrappedOffset);
        _queued.insert(
          insertAt,
          _makeEntry(_context[trackIdx], origin: QueueOrigin.manual),
        );
        _changed();
      } else {
        final wrapCount = _position < 0 ? 0 : _position + (_fromQueue ? 1 : 0);
        if (wrappedOffset >= wrapCount) return;
        final trackIdx = _order[wrappedOffset];
        _recordUndoSnapshot();
        _queued.insert(
          insertAt,
          _makeEntry(_context[trackIdx], origin: QueueOrigin.manual),
        );
        _changed();
      }
    }
  }

  /// Reorders two upcoming tracks within the remaining current pass of
  /// `_order` (without modifying the underlying album or playlist on disk).
  void reorderUpcoming(int oldIndex, int newIndex) {
    _checkOwner();
    final remainingCount = _order.length - (_position + 1);
    if (oldIndex < 0 ||
        oldIndex >= remainingCount ||
        newIndex < 0 ||
        newIndex >= remainingCount ||
        oldIndex == newIndex) {
      return;
    }
    _recordUndoSnapshot();
    final updated = List<int>.of(_order);
    final moved = updated.removeAt(_position + 1 + oldIndex);
    updated.insert(_position + 1 + newIndex, moved);
    _order = updated;
    _nextCycleOrder = null;
    _changed(context: true);
  }

  /// Removes one upcoming track from the remaining active session order.
  void removeUpcoming(int upcomingIndex) {
    _checkOwner();
    final remainingCount = _order.length - (_position + 1);
    if (upcomingIndex < 0 || upcomingIndex >= remainingCount) return;
    _recordUndoSnapshot();
    _order = List<int>.of(_order)..removeAt(_position + 1 + upcomingIndex);
    _nextCycleOrder = null;
    _changed(context: true);
  }

  /// Jumps directly to [index] in [queued]: pushes current to history,
  /// discards manual-queue tracks ahead of [index] (reversible via [undo]),
  /// and makes the tapped track current.
  MusicTrack? jumpToQueued(int index) {
    _checkOwner();
    if (index < 0 || index >= _queued.length) return null;
    _recordUndoSnapshot();
    _pushHistory(_current);
    final chosen = _queued[index];
    _queued.removeRange(0, index + 1);
    _current = chosen;
    _fromQueue = true;
    _changed(resetResume: true);
    return _current!.track;
  }

  /// Jumps directly to [upcomingIndex] in [upcoming], pushing current to
  /// history and keeping [queued] intact.
  MusicTrack? jumpToUpcoming(int upcomingIndex) {
    _checkOwner();
    if (upcomingIndex < 0 || _order.isEmpty) return null;
    final remainingCount = _order.length - (_position + 1);

    if (upcomingIndex < remainingCount) {
      _recordUndoSnapshot();
      _pushHistory(_current);
      _position = _position + 1 + upcomingIndex;
      _fromQueue = false;
      _current = _contextEntries[_order[_position]];
      _playedContextIndices.add(_order[_position]);
      _changed(resetResume: true);
      return _current!.track;
    }

    if (_repeat == MusicRepeatMode.all) {
      final wrappedOffset = upcomingIndex - remainingCount;
      if (_shuffleMode.isOn) {
        final nextCycle = _ensureNextCycleOrder();
        if (wrappedOffset >= nextCycle.length) return null;
        _recordUndoSnapshot();
        _pushHistory(_current);
        _order = List<int>.of(nextCycle);
        _nextCycleOrder = null;
        _playedContextIndices.clear();
        _position = wrappedOffset;
        _fromQueue = false;
        _current = _contextEntries[_order[_position]];
        _playedContextIndices.add(_order[_position]);
        _changed(context: true, resetResume: true);
        return _current!.track;
      } else {
        final wrapCount = _position < 0 ? 0 : _position + (_fromQueue ? 1 : 0);
        if (wrappedOffset >= wrapCount) return null;
        _recordUndoSnapshot();
        _pushHistory(_current);
        _position = wrappedOffset;
        _fromQueue = false;
        _current = _contextEntries[_order[_position]];
        _playedContextIndices.add(_order[_position]);
        _changed(resetResume: true);
        return _current!.track;
      }
    }
    return null;
  }

  /// Replays the track at [recentIndex] in [recentHistory] (`0` is most
  /// recently played), pushing the current track onto history and keeping
  /// [queued] intact.
  MusicTrack? jumpToHistory(int recentIndex) {
    _checkOwner();
    if (recentIndex < 0 || recentIndex >= _history.length) return null;
    final rawIndex = _history.length - 1 - recentIndex;
    final target = _history[rawIndex];
    _recordUndoSnapshot();
    _pushHistory(_current);
    _current = _makeEntry(
      target.entry.track,
      origin: QueueOrigin.manual,
      albumGroupId: target.entry.albumGroupId,
    );
    _fromQueue = true;
    _changed(resetResume: true);
    return _current!.track;
  }

  /// Restores the queue to the snapshot captured before the most recent
  /// undoable edit. Returns true when a snapshot was restored. If the current
  /// entry did not change, its `entryId` stays identical so audio playback
  /// continues without reloading.
  bool undo() {
    _checkOwner();
    if (_undoStack.isEmpty) return false;
    final previousCurrentId = _current?.entryId;
    final snap = _undoStack.removeLast();
    final contextChanged =
        !identical(snap.context, _context) ||
        snap.order.length != _order.length;
    _context = snap.context;
    _contextEntries = snap.contextEntries;
    _contextId = snap.contextId;
    _order = List<int>.of(snap.order);
    _nextCycleOrder = snap.nextCycleOrder == null
        ? null
        : List<int>.of(snap.nextCycleOrder!);
    _position = snap.position;
    _queued
      ..clear()
      ..addAll(snap.queued);
    _current = snap.current;
    _fromQueue = snap.fromQueue;
    _shuffleMode = snap.shuffleMode;
    _lastActiveShuffleMode = snap.lastActiveShuffleMode;
    _repeat = snap.repeat;
    _source = snap.source;
    _playedContextIndices
      ..clear()
      ..addAll(snap.playedIndices);
    _history
      ..clear()
      ..addAll(snap.history);
    _changed(
      context: contextChanged,
      resetResume: _current?.entryId != previousCurrentId,
    );
    return true;
  }
}
