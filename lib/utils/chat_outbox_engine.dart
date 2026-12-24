import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/utils/chat_config.dart';

/// How [ChatOutboxEngine] classifies an error thrown by posting a message.
enum ChatOutboxErrorClass {
  /// Unreachable Quark, socket error, timeout, or dropped HTTP response.
  /// Holds the channel with backoff.
  transientNetwork,

  /// 5xx server failure. Holds the channel with backoff.
  transientServer,

  /// 401 expired/revoked session. Holds all channels until signed back in.
  transientAuth,

  /// 429 without `Retry-After` (per-account rate limiter #2485). Pauses every
  /// channel globally for the backoff interval.
  transientGlobalRateLimit,

  /// 429 with `Retry-After` (channel slow mode #4434). Holds only this channel
  /// until the `Retry-After` deadline.
  transientChannelSlowMode,

  /// Permanent refusal for this single message (400, 403, 409, 413, missing
  /// branch root). Moves the entry to failed and advances the channel queue.
  permanent,

  /// Permanent refusal indicating the channel itself is gone or access was
  /// revoked (404 on channel). Fails all queued entries for that channel.
  permanentChannelGone,
}

/// Classification of one send error, produced by an injectable classifier so
/// [ChatOutboxEngine] stays pure Dart and testable without HTTP dependencies.
class ChatOutboxErrorClassification {
  /// Creates a classification.
  const ChatOutboxErrorClassification(
    this.kind, {
    this.failureKind,
    this.retryAfter,
  });

  /// Transient vs permanent handling policy.
  final ChatOutboxErrorClass kind;

  /// Plain-language failure kind when [kind] is permanent.
  final ChatOutboxFailureKind? failureKind;

  /// Server-supplied delay when [kind] is
  /// [ChatOutboxErrorClass.transientChannelSlowMode].
  final Duration? retryAfter;
}

/// Seals message plaintext under a channel key version.
typedef ChatOutboxSealFn =
    Uint8List Function({
      required int channelId,
      required int keyVersion,
      required Uint8List plaintext,
      int? rootId,
    });

/// Opens message ciphertext under a channel key version, returning null if the
/// key is missing or decryption fails.
typedef ChatOutboxOpenFn =
    Uint8List? Function({
      required int channelId,
      required int keyVersion,
      required Uint8List ciphertext,
      int? rootId,
    });

/// Posts one sealed message to the Quark and returns the stored row (opaque to
/// the pure-Dart engine; passed through to `onStored`).
typedef ChatOutboxPostFn =
    Future<Object?> Function({
      required int channelId,
      required int keyVersion,
      required Uint8List ciphertext,
      required String clientMessageId,
      int? rootId,
    });

/// Ensures channel keys are current before flushing [channelId], returning the
/// channel's current key version.
typedef ChatOutboxEnsureKeysFn = Future<int> Function(int channelId);

/// Schedules [callback] after [delay] and returns a cancel function.
typedef ChatOutboxScheduleFn =
    void Function() Function(Duration delay, void Function() callback);

/// Pure-Dart durable outbox state machine and reconnect flusher (#3702).
///
/// Enforces:
/// - **Persist-before-return:** [enqueue] writes the updated outbox before
///   returning so the caller clears the composer only once the row is durable.
/// - **Crash recovery:** [hydrate] resets any persisted [ChatOutboxState.sending]
///   entry to [ChatOutboxState.queued] under its original `clientMessageId`.
/// - **Per-channel FIFO:** at most one request is in flight per channel;
///   independent channels flush in parallel.
/// - **Hold on transient, skip on permanent:** network/5xx/401/429 hold in
///   order without reordering later messages; permanent refusals (400, 403,
///   404, 409, 413) mark the bad entry failed and advance to the next entry.
/// - **Slow-mode vs rate-limit 429:** slow-mode 429 holds only its channel
///   until `Retry-After`; global rate-limit 429 pauses all channels.
/// - **Global pacing:** dispatches at most [maxPostsPerSecond] posts per second
///   across all channels combined.
/// - **Key rotation re-encryption:** when `ensureKeys` advances a channel's
///   version, queued entries are opened locally, re-sealed under the new
///   version with a fresh nonce and the same `clientMessageId`, persisted, and
///   posted.
/// - **Branch `alsoToChannel`:** replaces the stored branch reply atomically
///   with a channel quote-reply carrying the pre-assigned
///   `followUpClientMessageId`.
/// - **7-day expiry:** entries older than [expiry] transition to failed with
///   [ChatOutboxFailureKind.expired] instead of sending silently into a stale
///   conversation.
class ChatOutboxEngine {
  /// Creates an engine with injectable collaborators.
  ChatOutboxEngine({
    required ChatOutboxSealFn sealPlaintext,
    required ChatOutboxOpenFn openCiphertext,
    required ChatOutboxPostFn postMessage,
    required ChatOutboxEnsureKeysFn ensureKeys,
    required int Function(int channelId) currentKeyVersion,
    required ChatOutboxErrorClassification Function(
      Object error,
      ChatOutboxEntry entry,
    )
    classifyError,
    required Future<List<ChatOutboxEntry>> Function() loadEntries,
    required Future<void> Function(List<ChatOutboxEntry> entries) saveEntries,
    required Uint8List Function(Uint8List branchPlaintext, int rootId)
    buildFollowUpPlaintext,
    required String? Function(Uint8List plaintext) extractDraftText,
    bool Function(int channelId)? isChannelWaiting,
    bool Function(int channelId)? hasKeyMismatch,
    bool Function()? isOnline,
    bool Function()? isUnlocked,
    DateTime Function()? now,
    double Function()? randomFraction,
    String Function()? newClientMessageId,
    ChatOutboxScheduleFn? schedule,
    void Function(ChatOutboxEntry entry, Object? stored)? onStored,
    void Function()? onChanged,
    this.maxEntries = ChatConfig.outboxMaxEntriesNative,
    this.maxBytes = ChatConfig.outboxMaxBytesNative,
    this.expiry = ChatConfig.outboxExpiry,
    this.backoffInitial = ChatConfig.outboxBackoffInitial,
    this.backoffMax = ChatConfig.outboxBackoffMax,
    this.maxPostsPerSecond = ChatConfig.outboxMaxPostsPerSecond,
  }) : _sealPlaintext = sealPlaintext,
       _openCiphertext = openCiphertext,
       _postMessage = postMessage,
       _ensureKeys = ensureKeys,
       _currentKeyVersion = currentKeyVersion,
       _classifyError = classifyError,
       _loadEntries = loadEntries,
       _saveEntries = saveEntries,
       _buildFollowUpPlaintext = buildFollowUpPlaintext,
       _extractDraftText = extractDraftText,
       _isChannelWaiting = isChannelWaiting ?? ((_) => false),
       _hasKeyMismatch = hasKeyMismatch ?? ((_) => false),
       _isOnline = isOnline ?? (() => true),
       _isUnlocked = isUnlocked ?? (() => true),
       _now = now ?? (() => DateTime.now().toUtc()),
       _randomFraction = randomFraction ?? _defaultRandomFraction,
       _newClientMessageId = newClientMessageId ?? defaultClientMessageId,
       _schedule = schedule ?? _defaultSchedule,
       _onStored = onStored,
       _onChanged = onChanged;

  final ChatOutboxSealFn _sealPlaintext;
  final ChatOutboxOpenFn _openCiphertext;
  final ChatOutboxPostFn _postMessage;
  final ChatOutboxEnsureKeysFn _ensureKeys;
  final int Function(int channelId) _currentKeyVersion;
  final ChatOutboxErrorClassification Function(
    Object error,
    ChatOutboxEntry entry,
  )
  _classifyError;
  final Future<List<ChatOutboxEntry>> Function() _loadEntries;
  final Future<void> Function(List<ChatOutboxEntry> entries) _saveEntries;
  final Uint8List Function(Uint8List branchPlaintext, int rootId)
  _buildFollowUpPlaintext;
  final String? Function(Uint8List plaintext) _extractDraftText;
  final bool Function(int channelId) _isChannelWaiting;
  final bool Function(int channelId) _hasKeyMismatch;
  final bool Function() _isOnline;
  final bool Function() _isUnlocked;
  final DateTime Function() _now;
  final double Function() _randomFraction;
  final String Function() _newClientMessageId;
  final ChatOutboxScheduleFn _schedule;
  final void Function(ChatOutboxEntry entry, Object? stored)? _onStored;
  final void Function()? _onChanged;

  /// Maximum queued/failed entries held at once.
  final int maxEntries;

  /// Maximum serialized byte size of the outbox payload (0 disables the byte
  /// check).
  final int maxBytes;

  /// How long an entry waits before expiring to failed.
  final Duration expiry;

  /// Base backoff duration after the first transient failure.
  final Duration backoffInitial;

  /// Maximum backoff duration between transient retries.
  final Duration backoffMax;

  /// Global outbound post pacing cap per rolling 1-second window.
  final int maxPostsPerSecond;

  List<ChatOutboxEntry> _entries = const [];
  final Set<int> _inFlightChannels = {};
  final List<DateTime> _recentPostTimes = [];
  DateTime? _globalPauseUntil;
  bool _authPaused = false;
  bool _disposed = false;
  void Function()? _cancelScheduledFlush;
  DateTime? _scheduledFlushAt;

  /// All outbox entries in enqueue order.
  List<ChatOutboxEntry> get entries => List.unmodifiable(_entries);

  /// Entries for [channelId], scoped to [rootId] (null for channel messages,
  /// non-null for a side conversation), oldest first.
  List<ChatOutboxEntry> entriesFor(int channelId, {int? rootId}) => [
    for (final entry in _entries)
      if (entry.channelId == channelId && entry.rootId == rootId) entry,
  ];

  /// Total number of unsent entries across all channels.
  int get pendingCount => _entries.length;

  /// Whether flushing is paused waiting on session re-authentication (401).
  bool get isAuthPaused => _authPaused;

  /// Loads persisted entries, resets any crash-interrupted [ChatOutboxState.sending]
  /// entries back to [ChatOutboxState.queued], expires entries older than
  /// [expiry], and notifies listeners.
  Future<void> hydrate() async {
    final loaded = await _loadEntries();
    if (_disposed) return;
    var mutated = false;
    final now = _now();
    final restored = <ChatOutboxEntry>[];
    for (var entry in loaded) {
      if (entry.state == ChatOutboxState.sending) {
        entry = entry.copyWith(state: ChatOutboxState.queued);
        mutated = true;
      }
      if (entry.state == ChatOutboxState.queued && _isExpired(entry, now)) {
        entry = entry.copyWith(
          state: ChatOutboxState.failed,
          failureKind: ChatOutboxFailureKind.expired,
          clearNextAttemptAt: true,
        );
        mutated = true;
      }
      restored.add(entry);
    }
    _entries = restored;
    if (mutated) {
      await _persist();
    }
    _notify();
  }

  /// Seals [plaintext] under [channelId]'s current key version, persists the
  /// new [ChatOutboxState.queued] entry durably before returning, and kicks off
  /// a flush when online.
  ///
  /// Throws [ChatOutboxFullException] if adding this entry would exceed
  /// [maxEntries] or [maxBytes]. Throws [StateError] when the channel has no
  /// current key version to seal under.
  Future<ChatOutboxEntry> enqueue({
    required int channelId,
    required Uint8List plaintext,
    int? rootId,
    bool alsoToChannel = false,
  }) async {
    if (_entries.length >= maxEntries) {
      throw const ChatOutboxFullException();
    }
    final keyVersion = _currentKeyVersion(channelId);
    if (keyVersion <= 0) {
      throw StateError('no channel key for channel $channelId');
    }
    final ciphertext = _sealPlaintext(
      channelId: channelId,
      keyVersion: keyVersion,
      plaintext: plaintext,
      rootId: rootId,
    );
    final entry = ChatOutboxEntry(
      clientMessageId: _newClientMessageId(),
      channelId: channelId,
      rootId: rootId,
      alsoToChannel: rootId != null && alsoToChannel,
      followUpClientMessageId: rootId != null && alsoToChannel
          ? _newClientMessageId()
          : null,
      keyVersion: keyVersion,
      ciphertext: ciphertext,
      writtenAt: _now(),
      state: ChatOutboxState.queued,
    );
    final next = [..._entries, entry];
    if (maxBytes > 0 && ChatOutboxEntry.encodeList(next).length > maxBytes) {
      throw const ChatOutboxFullException();
    }
    _entries = next;
    await _persist();
    _notify();
    if (_isOnline() && _isUnlocked()) {
      unawaited(flush());
    }
    return entry;
  }

  /// Clears any auth or backoff pause and attempts to flush every eligible
  /// channel's queue in strict per-channel FIFO order.
  Future<void> flush({bool clearPauses = false}) async {
    if (_disposed) return;
    if (clearPauses) {
      _authPaused = false;
      _globalPauseUntil = null;
      _clearChannelDelays();
    }
    if (!_isUnlocked() || !_isOnline() || _authPaused) return;
    final now = _now();
    if (_expireDue(now)) {
      await _persist();
      _notify();
    }
    final globalUntil = _globalPauseUntil;
    if (globalUntil != null && now.isBefore(globalUntil)) {
      _scheduleAt(globalUntil);
      return;
    }

    final channels = <int>{};
    for (final entry in _entries) {
      if (entry.state == ChatOutboxState.queued) {
        channels.add(entry.channelId);
      }
    }
    final futures = <Future<void>>[];
    for (final channelId in channels) {
      if (_inFlightChannels.contains(channelId)) continue;
      if (_isChannelWaiting(channelId) || _hasKeyMismatch(channelId)) continue;
      futures.add(_drainChannel(channelId));
    }
    if (futures.isNotEmpty) {
      await Future.wait(futures);
    }
  }

  /// Moves a failed entry back to the tail of its channel's queue as
  /// [ChatOutboxState.queued], resetting attempts, expiry timestamp (when
  /// expired), and re-sealing with a fresh nonce when the failure was a 409
  /// nonce conflict.
  Future<void> retry(String clientMessageId) async {
    final index = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (index < 0) return;
    final entry = _entries[index];
    if (entry.state != ChatOutboxState.failed) return;

    var keyVersion = entry.keyVersion;
    var ciphertext = entry.ciphertext;
    if (entry.failureKind == ChatOutboxFailureKind.conflict) {
      final plain = _openCiphertext(
        channelId: entry.channelId,
        keyVersion: entry.keyVersion,
        ciphertext: entry.ciphertext,
        rootId: entry.rootId,
      );
      if (plain != null) {
        final targetVersion = _currentKeyVersion(entry.channelId);
        keyVersion = targetVersion > 0 ? targetVersion : entry.keyVersion;
        ciphertext = _sealPlaintext(
          channelId: entry.channelId,
          keyVersion: keyVersion,
          plaintext: plain,
          rootId: entry.rootId,
        );
      }
    }

    final refreshed = entry.copyWith(
      keyVersion: keyVersion,
      ciphertext: ciphertext,
      writtenAt: entry.failureKind == ChatOutboxFailureKind.expired
          ? _now()
          : entry.writtenAt,
      state: ChatOutboxState.queued,
      clearFailureKind: true,
      attempts: 0,
      clearNextAttemptAt: true,
    );
    // Move to the tail of its channel's queue so it never cuts ahead of
    // earlier queued messages.
    final without = [
      for (var i = 0; i < _entries.length; i++)
        if (i != index) _entries[i],
    ];
    final lastChannelIndex = without.lastIndexWhere(
      (e) => e.channelId == entry.channelId,
    );
    final insertAt = lastChannelIndex < 0
        ? without.length
        : lastChannelIndex + 1;
    without.insert(insertAt, refreshed);
    _entries = without;
    _authPaused = false;
    await _persist();
    _notify();
    if (_isOnline() && _isUnlocked()) {
      unawaited(flush());
    }
  }

  /// Removes [clientMessageId] from the outbox without sending it.
  /// Does nothing if the entry is currently in flight ([ChatOutboxState.sending]).
  Future<bool> discard(String clientMessageId) async {
    final index = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (index < 0) return false;
    if (_entries[index].state == ChatOutboxState.sending) return false;
    _entries = [
      for (var i = 0; i < _entries.length; i++)
        if (i != index) _entries[i],
    ];
    await _persist();
    _notify();
    return true;
  }

  /// Decrypts [clientMessageId]'s text for returning to the composer draft
  /// (returning null for stickers or unreadable ciphertext) and removes the
  /// entry from the outbox. Returns null and leaves the entry intact if it is
  /// currently in flight ([ChatOutboxState.sending]).
  Future<String?> takeForDraft(String clientMessageId) async {
    final index = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (index < 0) return null;
    final entry = _entries[index];
    if (entry.state == ChatOutboxState.sending) return null;
    final plain = _openCiphertext(
      channelId: entry.channelId,
      keyVersion: entry.keyVersion,
      ciphertext: entry.ciphertext,
      rootId: entry.rootId,
    );
    final draft = plain == null ? null : _extractDraftText(plain);
    _entries = [
      for (var i = 0; i < _entries.length; i++)
        if (i != index) _entries[i],
    ];
    await _persist();
    _notify();
    return draft;
  }

  /// Removes every entry for [channelId] (used when the user leaves or loses a
  /// channel).
  Future<void> clearChannel(int channelId) async {
    final had = _entries.any((e) => e.channelId == channelId);
    if (!had) return;
    _entries = [
      for (final e in _entries)
        if (e.channelId != channelId) e,
    ];
    await _persist();
    _notify();
  }

  /// Drops all in-memory state (for example on lock or sign-out). Does not
  /// write to storage; callers wipe storage separately on sign-out.
  void resetMemory() {
    _cancelScheduledFlush?.call();
    _cancelScheduledFlush = null;
    _scheduledFlushAt = null;
    _entries = const [];
    _inFlightChannels.clear();
    _recentPostTimes.clear();
    _globalPauseUntil = null;
    _authPaused = false;
    _notify();
  }

  /// Cancels pending timers and stops further flushes.
  void dispose() {
    _disposed = true;
    _cancelScheduledFlush?.call();
    _cancelScheduledFlush = null;
    _scheduledFlushAt = null;
  }

  Future<void> _drainChannel(int channelId) async {
    if (!_inFlightChannels.add(channelId)) return;
    try {
      while (!_disposed && _isUnlocked() && _isOnline() && !_authPaused) {
        final now = _now();
        final globalUntil = _globalPauseUntil;
        if (globalUntil != null && now.isBefore(globalUntil)) {
          _scheduleAt(globalUntil);
          return;
        }
        if (_expireDue(now)) {
          await _persist();
          _notify();
        }
        final headIndex = _entries.indexWhere(
          (e) => e.channelId == channelId && e.state == ChatOutboxState.queued,
        );
        if (headIndex < 0) return;
        var entry = _entries[headIndex];

        if (_isChannelWaiting(channelId) || _hasKeyMismatch(channelId)) {
          return;
        }
        final waitUntil = entry.nextAttemptAt;
        if (waitUntil != null && now.isBefore(waitUntil)) {
          _scheduleAt(waitUntil);
          return;
        }

        // Respect the global steady-state pacing cap (5 posts/second).
        final paceUntil = _paceDeadline(now);
        if (paceUntil != null) {
          _scheduleAt(paceUntil);
          return;
        }

        // Check channel key version before posting; re-encrypt under the
        // newest version with a fresh nonce and the SAME clientMessageId.
        final ensured = await _ensureLatestKey(entry);
        if (_disposed || !_isUnlocked()) return;
        if (ensured == null) {
          // ensureKeys hit a transient failure, waiting state, or mismatch.
          return;
        }
        entry = ensured;

        // Re-locate in case the list changed while awaiting ensureKeys.
        final currentIdx = _entries.indexWhere(
          (e) => e.clientMessageId == entry.clientMessageId,
        );
        if (currentIdx < 0 ||
            _entries[currentIdx].state != ChatOutboxState.queued) {
          continue;
        }

        // Persist sending state before the network POST so a crash mid-flight
        // is observable and recovers cleanly to queued on restart.
        entry = entry.copyWith(
          state: ChatOutboxState.sending,
          clearNextAttemptAt: true,
        );
        _replaceAt(currentIdx, entry);
        await _persist();
        _notify();

        _recordPostTime(_now());
        try {
          final stored = await _postMessage(
            channelId: entry.channelId,
            keyVersion: entry.keyVersion,
            ciphertext: entry.ciphertext,
            clientMessageId: entry.clientMessageId,
            rootId: entry.rootId,
          );
          if (_disposed) return;
          await _completeStored(entry, stored);
        } catch (error) {
          if (_disposed) return;
          final shouldContinue = await _handlePostFailure(entry, error);
          if (!shouldContinue) return;
        }
      }
    } finally {
      _inFlightChannels.remove(channelId);
    }
  }

  /// Ensures [entry] is sealed under its channel's newest key version. Returns
  /// the ready-to-send entry (re-encrypted and persisted if the key rotated),
  /// or null if sending must hold for now.
  Future<ChatOutboxEntry?> _ensureLatestKey(ChatOutboxEntry entry) async {
    final int latestVersion;
    try {
      latestVersion = await _ensureKeys(entry.channelId);
    } catch (error) {
      if (_disposed) return null;
      final classified = _classifyError(error, entry);
      if (classified.kind == ChatOutboxErrorClass.permanentChannelGone) {
        await _failChannel(entry.channelId, ChatOutboxFailureKind.channelGone);
      } else {
        await _holdTransient(entry, classified);
      }
      return null;
    }
    if (_disposed || !_isUnlocked()) return null;
    if (_isChannelWaiting(entry.channelId) ||
        _hasKeyMismatch(entry.channelId)) {
      return null;
    }
    if (latestVersion > entry.keyVersion) {
      final plain = _openCiphertext(
        channelId: entry.channelId,
        keyVersion: entry.keyVersion,
        ciphertext: entry.ciphertext,
        rootId: entry.rootId,
      );
      if (plain == null) {
        // Without the old key we cannot re-encrypt; post what we have and let
        // the Quark decide (or return the stored row on a lost-ack retry).
        return entry;
      }
      final updatedCiphertext = _sealPlaintext(
        channelId: entry.channelId,
        keyVersion: latestVersion,
        plaintext: plain,
        rootId: entry.rootId,
      );
      final updated = entry.copyWith(
        keyVersion: latestVersion,
        ciphertext: updatedCiphertext,
      );
      final idx = _entries.indexWhere(
        (e) => e.clientMessageId == entry.clientMessageId,
      );
      if (idx >= 0) {
        _replaceAt(idx, updated);
        await _persist();
      }
      return updated;
    }
    return entry;
  }

  Future<void> _completeStored(ChatOutboxEntry entry, Object? stored) async {
    final idx = _entries.indexWhere(
      (e) => e.clientMessageId == entry.clientMessageId,
    );
    if (idx < 0) return;

    ChatOutboxEntry? followUp;
    if (entry.alsoToChannel &&
        entry.rootId != null &&
        entry.followUpClientMessageId != null) {
      final plain = _openCiphertext(
        channelId: entry.channelId,
        keyVersion: entry.keyVersion,
        ciphertext: entry.ciphertext,
        rootId: entry.rootId,
      );
      if (plain != null) {
        final followUpPlain = _buildFollowUpPlaintext(plain, entry.rootId!);
        final version = _currentKeyVersion(entry.channelId);
        final useVersion = version > 0 ? version : entry.keyVersion;
        final followUpCipher = _sealPlaintext(
          channelId: entry.channelId,
          keyVersion: useVersion,
          plaintext: followUpPlain,
        );
        followUp = ChatOutboxEntry(
          clientMessageId: entry.followUpClientMessageId!,
          channelId: entry.channelId,
          keyVersion: useVersion,
          ciphertext: followUpCipher,
          writtenAt: entry.writtenAt,
          state: ChatOutboxState.queued,
        );
      }
    }

    final next = <ChatOutboxEntry>[];
    for (var i = 0; i < _entries.length; i++) {
      if (i == idx) {
        if (followUp != null) next.add(followUp);
        continue;
      }
      next.add(_entries[i]);
    }
    _entries = next;
    await _persist();
    _onStored?.call(entry, stored);
    _notify();
  }

  /// Handles a failed POST. Returns true when this channel's queue should
  /// advance immediately to the next queued entry (permanent failure), false
  /// when the channel must hold (transient failure).
  Future<bool> _handlePostFailure(ChatOutboxEntry entry, Object error) async {
    final classified = _classifyError(error, entry);
    switch (classified.kind) {
      case ChatOutboxErrorClass.permanent:
        await _failEntry(
          entry.clientMessageId,
          classified.failureKind ?? ChatOutboxFailureKind.permanent,
        );
        return true;
      case ChatOutboxErrorClass.permanentChannelGone:
        await _failChannel(
          entry.channelId,
          classified.failureKind ?? ChatOutboxFailureKind.channelGone,
        );
        return false;
      case ChatOutboxErrorClass.transientNetwork ||
          ChatOutboxErrorClass.transientServer ||
          ChatOutboxErrorClass.transientAuth ||
          ChatOutboxErrorClass.transientGlobalRateLimit ||
          ChatOutboxErrorClass.transientChannelSlowMode:
        await _holdTransient(entry, classified);
        return false;
    }
  }

  Future<void> _holdTransient(
    ChatOutboxEntry entry,
    ChatOutboxErrorClassification classified,
  ) async {
    final idx = _entries.indexWhere(
      (e) => e.clientMessageId == entry.clientMessageId,
    );
    if (idx < 0) return;

    final now = _now();
    final nextAttempts = entry.attempts + 1;

    switch (classified.kind) {
      case ChatOutboxErrorClass.transientAuth:
        _authPaused = true;
        _replaceAt(
          idx,
          entry.copyWith(
            state: ChatOutboxState.queued,
            clearNextAttemptAt: true,
          ),
        );
        await _persist();
        _notify();
      case ChatOutboxErrorClass.transientGlobalRateLimit:
        final delay = _computeBackoff(nextAttempts);
        final until = now.add(delay);
        _globalPauseUntil = until;
        _replaceAt(
          idx,
          entry.copyWith(
            state: ChatOutboxState.queued,
            attempts: nextAttempts,
            clearNextAttemptAt: true,
          ),
        );
        await _persist();
        _notify();
        _scheduleAt(until);
      case ChatOutboxErrorClass.transientChannelSlowMode:
        final delay = classified.retryAfter ?? _computeBackoff(nextAttempts);
        final until = now.add(delay);
        _replaceAt(
          idx,
          entry.copyWith(
            state: ChatOutboxState.queued,
            attempts: nextAttempts,
            nextAttemptAt: until,
          ),
        );
        await _persist();
        _notify();
        _scheduleAt(until);
      case ChatOutboxErrorClass.transientNetwork ||
          ChatOutboxErrorClass.transientServer:
        final delay = _computeBackoff(nextAttempts);
        final until = now.add(delay);
        _replaceAt(
          idx,
          entry.copyWith(
            state: ChatOutboxState.queued,
            attempts: nextAttempts,
            nextAttemptAt: until,
          ),
        );
        await _persist();
        _notify();
        if (_isOnline()) {
          _scheduleAt(until);
        }
      case ChatOutboxErrorClass.permanent ||
          ChatOutboxErrorClass.permanentChannelGone:
        break;
    }
  }

  Future<void> _failEntry(
    String clientMessageId,
    ChatOutboxFailureKind kind,
  ) async {
    final idx = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (idx < 0) return;
    _replaceAt(
      idx,
      _entries[idx].copyWith(
        state: ChatOutboxState.failed,
        failureKind: kind,
        clearNextAttemptAt: true,
      ),
    );
    await _persist();
    _notify();
  }

  Future<void> _failChannel(int channelId, ChatOutboxFailureKind kind) async {
    var changed = false;
    final next = <ChatOutboxEntry>[];
    for (final entry in _entries) {
      if (entry.channelId == channelId &&
          entry.state != ChatOutboxState.failed) {
        next.add(
          entry.copyWith(
            state: ChatOutboxState.failed,
            failureKind: kind,
            clearNextAttemptAt: true,
          ),
        );
        changed = true;
      } else {
        next.add(entry);
      }
    }
    if (!changed) return;
    _entries = next;
    await _persist();
    _notify();
  }

  bool _expireDue(DateTime now) {
    var changed = false;
    final next = <ChatOutboxEntry>[];
    for (final entry in _entries) {
      if (entry.state == ChatOutboxState.queued && _isExpired(entry, now)) {
        next.add(
          entry.copyWith(
            state: ChatOutboxState.failed,
            failureKind: ChatOutboxFailureKind.expired,
            clearNextAttemptAt: true,
          ),
        );
        changed = true;
      } else {
        next.add(entry);
      }
    }
    if (changed) _entries = next;
    return changed;
  }

  bool _isExpired(ChatOutboxEntry entry, DateTime now) =>
      now.difference(entry.writtenAt) >= expiry;

  void _clearChannelDelays() {
    var changed = false;
    final next = <ChatOutboxEntry>[];
    for (final entry in _entries) {
      if (entry.state == ChatOutboxState.queued &&
          entry.nextAttemptAt != null) {
        next.add(entry.copyWith(clearNextAttemptAt: true));
        changed = true;
      } else {
        next.add(entry);
      }
    }
    if (changed) _entries = next;
  }

  Duration _computeBackoff(int attempts) {
    final shift = (attempts - 1).clamp(0, 10);
    final rawMs = backoffInitial.inMilliseconds * (1 << shift);
    final capMs = rawMs > backoffMax.inMilliseconds
        ? backoffMax.inMilliseconds
        : rawMs;
    final fraction = _randomFraction().clamp(0.0, 1.0);
    // Full jitter in [backoffInitial/2, capMs], always at least 1 ms so timers
    // advance deterministically.
    final jitteredMs = max(1, (capMs * fraction).round());
    return Duration(milliseconds: jitteredMs);
  }

  DateTime? _paceDeadline(DateTime now) {
    if (maxPostsPerSecond <= 0) return null;
    final windowStart = now.subtract(const Duration(seconds: 1));
    _recentPostTimes.removeWhere((t) => !t.isAfter(windowStart));
    if (_recentPostTimes.length < maxPostsPerSecond) return null;
    return _recentPostTimes.first.add(const Duration(seconds: 1));
  }

  void _recordPostTime(DateTime now) {
    final windowStart = now.subtract(const Duration(seconds: 1));
    _recentPostTimes.removeWhere((t) => !t.isAfter(windowStart));
    _recentPostTimes.add(now);
  }

  void _scheduleAt(DateTime when) {
    if (_disposed) return;
    final existing = _scheduledFlushAt;
    if (existing != null && !when.isBefore(existing)) return;
    _cancelScheduledFlush?.call();
    _scheduledFlushAt = when;
    final delay = when.difference(_now());
    _cancelScheduledFlush = _schedule(
      delay.isNegative ? Duration.zero : delay,
      () {
        _cancelScheduledFlush = null;
        _scheduledFlushAt = null;
        if (!_disposed) unawaited(flush());
      },
    );
  }

  void _replaceAt(int index, ChatOutboxEntry entry) {
    _entries = [
      for (var i = 0; i < _entries.length; i++)
        if (i == index) entry else _entries[i],
    ];
  }

  Future<void> _persist() => _saveEntries(List.unmodifiable(_entries));

  void _notify() {
    if (!_disposed) _onChanged?.call();
  }

  /// Generates 128 random bits as 32 lowercase hex characters (#3531).
  static String defaultClientMessageId() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  static final Random _jitterRandom = Random();

  static double _defaultRandomFraction() => _jitterRandom.nextDouble();

  static void Function() _defaultSchedule(
    Duration delay,
    void Function() callback,
  ) {
    final timer = Timer(delay, callback);
    return timer.cancel;
  }
}
