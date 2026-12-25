import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/utils/chat_config.dart';

/// How [ChatOutboxEngine] classifies an error thrown by uploading an
/// attachment or posting a message.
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

  /// HTTP 409 on `PUT .../attachments/{id}` (`ErrAttachmentExists`): this
  /// client's random 256-bit attachment id is already stored on the Quark
  /// (for example after a lost upload ACK or crash right after commit).
  attachmentAlreadyExists,

  /// HTTP 404 on `POST .../messages` because an unbound attachment was swept
  /// on the Quark before the message posted. The engine re-uploads once if
  /// the copied file is still in app storage.
  attachmentNotFoundOnServer,

  /// Permanent refusal for this single message (400, 403, 409, 413, missing
  /// branch root, missing local attachment). Moves the entry to failed and
  /// advances the channel queue.
  permanent,

  /// Permanent refusal indicating the channel itself is gone or access was
  /// revoked (404 on channel). Fails all queued entries for that channel.
  permanentChannelGone,
}

/// Classification of one send or upload error, produced by an injectable
/// classifier so [ChatOutboxEngine] stays pure Dart and testable without HTTP
/// dependencies.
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

/// One sealed attachment prepared for queuing in [ChatOutboxEngine].
class ChatOutboxStagedAttachment {
  /// Creates a staged attachment input.
  const ChatOutboxStagedAttachment({
    required this.metadata,
    required this.openSealedStream,
  });

  /// Metadata recorded on the outbox entry.
  final ChatOutboxAttachment metadata;

  /// Opens a stream of the sealed attachment ciphertext to copy into app
  /// storage.
  final Stream<List<int>> Function() openSealedStream;
}

/// Outcome of one attachment upload attempt.
class ChatOutboxUploadResult {
  /// Creates an upload result.
  const ChatOutboxUploadResult({
    required this.uploadedBytes,
    required this.completed,
    this.alreadyExists = false,
  });

  /// Bytes confirmed uploaded so far.
  final int uploadedBytes;

  /// Whether the Quark confirmed the entire attachment is stored.
  final bool completed;

  /// Whether the server reported the attachment was already stored (HTTP 409).
  final bool alreadyExists;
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
      List<String>? attachmentIds,
      int? rootId,
    });

/// Uploads (or resumes uploading from [offset]) one staged attachment's sealed
/// ciphertext to the Quark.
typedef ChatOutboxUploadAttachmentFn =
    Future<ChatOutboxUploadResult> Function({
      required int channelId,
      required String attachmentId,
      required int offset,
      required int totalBytes,
      required Stream<List<int>> Function(int startOffset) openStream,
      required Future<void> Function(int uploadedBytes) onProgress,
      required bool Function() isCanceled,
    });

/// Returns available free bytes in app storage, or null when unavailable.
typedef ChatOutboxCheckFreeSpaceFn = Future<int?> Function();

/// Copies one sealed attachment stream into app storage under [attachmentId].
typedef ChatOutboxStageAttachmentFn =
    Future<void> Function(String attachmentId, Stream<List<int>> sealedStream);

/// Returns the staged byte length of [attachmentId] in app storage, or null
/// when the file has been removed or is unreadable.
typedef ChatOutboxAttachmentSizeFn = Future<int?> Function(String attachmentId);

/// Opens a stream of staged [attachmentId] starting at byte offset [start], or
/// returns null when missing.
typedef ChatOutboxOpenAttachmentFn =
    Future<Stream<List<int>>?> Function(String attachmentId, {int start});

/// Deletes staged [attachmentId] from app storage if present.
typedef ChatOutboxDeleteAttachmentFn =
    Future<void> Function(String attachmentId);

/// Lists staged attachment ids currently stored in app storage.
typedef ChatOutboxListAttachmentsFn = Future<List<String>> Function();

/// Ensures channel keys are current before flushing [channelId], returning the
/// channel's current key version.
typedef ChatOutboxEnsureKeysFn = Future<int> Function(int channelId);

/// Schedules [callback] after [delay] and returns a cancel function.
typedef ChatOutboxScheduleFn =
    void Function() Function(Duration delay, void Function() callback);

/// Pure-Dart durable outbox state machine and reconnect flusher (#3702).
///
/// Enforces:
/// - **Persist-before-return:** [enqueue] and [enqueueWithAttachments] copy
///   attachments to app storage (checking size limits and free disk space) and
///   write the updated outbox before returning so the caller clears the
///   composer only once the row is durable.
/// - **Crash recovery:** [hydrate] resets any persisted [ChatOutboxState.sending]
///   entry to [ChatOutboxState.queued] under its original `clientMessageId`,
///   preserving each attachment's persisted upload offset and completion flag,
///   and sweeps unreferenced orphan attachment files.
/// - **Resumable attachment upload:** uploads each staged attachment before
///   posting the message, persists progress via `onProgress`, resumes from
///   `uploadedBytes` after interruptions or app kills, skips already-uploaded
///   attachments (including HTTP 409 `ErrAttachmentExists` after a lost ACK),
///   and deletes staged files once stored or canceled.
/// - **Per-channel FIFO:** at most one request is in flight per channel;
///   independent channels flush in parallel.
/// - **Hold on transient, skip on permanent:** network/5xx/401/429 hold in
///   order without reordering later messages; permanent refusals (400, 403,
///   404, 409, 413, removed local attachment) mark the bad entry failed and
///   advance to the next entry.
/// - **Cancel & edit-while-waiting:** [cancel] drops a queued, failed, or
///   currently-uploading entry and deletes its staged attachment files;
///   [editWaiting] updates a waiting or failed entry's ciphertext in place
///   without losing its queue slot, `clientMessageId`, or staged attachments.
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
    Uint8List Function(Uint8List plaintext, DateTime scheduledFor)?
    stampScheduledPlaintext,
    ChatOutboxUploadAttachmentFn? uploadAttachment,
    ChatOutboxCheckFreeSpaceFn? checkFreeSpace,
    ChatOutboxStageAttachmentFn? stageAttachment,
    ChatOutboxAttachmentSizeFn? attachmentSize,
    ChatOutboxOpenAttachmentFn? openAttachment,
    ChatOutboxDeleteAttachmentFn? deleteAttachment,
    ChatOutboxListAttachmentsFn? listAttachments,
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
    this.maxAttachmentBytes = ChatConfig.maxAttachmentBytes,
    this.maxAttachmentsPerMessage = ChatConfig.maxAttachmentsPerMessage,
    this.minFreeDiskBytes = ChatConfig.outboxMinFreeDiskBytes,
    this.isWebStorage = false,
    this.expiry = ChatConfig.outboxExpiry,
    this.backoffInitial = ChatConfig.outboxBackoffInitial,
    this.backoffMax = ChatConfig.outboxBackoffMax,
    this.maxPostsPerSecond = ChatConfig.outboxMaxPostsPerSecond,
    this.lateScheduleThreshold = ChatConfig.scheduledLateThreshold,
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
       _stampScheduledPlaintext = stampScheduledPlaintext,
       _uploadAttachment = uploadAttachment,
       _checkFreeSpace = checkFreeSpace,
       _stageAttachment = stageAttachment,
       _attachmentSize = attachmentSize,
       _openAttachment = openAttachment,
       _deleteAttachment = deleteAttachment,
       _listAttachments = listAttachments,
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
  final Uint8List Function(Uint8List plaintext, DateTime scheduledFor)?
  _stampScheduledPlaintext;
  final ChatOutboxUploadAttachmentFn? _uploadAttachment;
  final ChatOutboxCheckFreeSpaceFn? _checkFreeSpace;
  final ChatOutboxStageAttachmentFn? _stageAttachment;
  final ChatOutboxAttachmentSizeFn? _attachmentSize;
  final ChatOutboxOpenAttachmentFn? _openAttachment;
  final ChatOutboxDeleteAttachmentFn? _deleteAttachment;
  final ChatOutboxListAttachmentsFn? _listAttachments;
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

  /// Maximum serialized byte size of the outbox manifest payload (0 disables
  /// the byte check).
  final int maxBytes;

  /// Maximum sealed bytes allowed for one attachment.
  final int maxAttachmentBytes;

  /// Maximum attachments allowed on one message.
  final int maxAttachmentsPerMessage;

  /// Minimum free disk headroom required when copying attachments to storage.
  final int minFreeDiskBytes;

  /// Whether this engine targets browser `sessionStorage`.
  final bool isWebStorage;

  /// How long an entry waits before expiring to failed.
  final Duration expiry;

  /// Base backoff duration after the first transient failure.
  final Duration backoffInitial;

  /// Maximum backoff duration between transient retries.
  final Duration backoffMax;

  /// Global outbound post pacing cap per rolling 1-second window.
  final int maxPostsPerSecond;

  /// Delay past `scheduledFor` after which `stampScheduledPlaintext` embeds the
  /// scheduled timestamp inside the message ciphertext before posting (#5499).
  final Duration lateScheduleThreshold;

  List<ChatOutboxEntry> _entries = const [];
  final Set<int> _inFlightChannels = {};
  final Set<String> _uploadingAttachmentEntryIds = {};
  final Set<String> _canceledIds = {};
  final List<DateTime> _recentPostTimes = [];
  DateTime? _globalPauseUntil;
  bool _authPaused = false;
  bool _disposed = false;
  void Function()? _cancelScheduledFlush;
  DateTime? _scheduledFlushAt;
  void Function()? _cancelDeliveryTimer;
  DateTime? _deliveryTimerAt;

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

  /// Whether [clientMessageId] is currently uploading staged attachments
  /// (before `POST /messages` has fired) and can still be canceled cleanly.
  bool isUploadingAttachments(String clientMessageId) =>
      _uploadingAttachmentEntryIds.contains(clientMessageId);

  /// Loads persisted entries, resets any crash-interrupted
  /// [ChatOutboxState.sending] entries back to [ChatOutboxState.queued] while
  /// preserving persisted attachment upload progress, expires entries older
  /// than [expiry], sweeps orphan staged attachment files, and notifies
  /// listeners.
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
    await _sweepOrphanAttachments();
    _syncScheduledDeliveryTimer();
    _notify();
  }

  /// Seals [plaintext] under [channelId]'s current key version, persists the
  /// new [ChatOutboxState.queued] entry durably before returning, and kicks off
  /// a flush when online (or arms a timer when [scheduledFor] is in the
  /// future, #5499).
  ///
  /// Throws [ChatOutboxFullException] if adding this entry would exceed
  /// [maxEntries] or [maxBytes]. Throws [StateError] when the channel has no
  /// current key version to seal under.
  Future<ChatOutboxEntry> enqueue({
    required int channelId,
    required Uint8List plaintext,
    int? rootId,
    bool alsoToChannel = false,
    DateTime? scheduledFor,
  }) => enqueueWithAttachments(
    channelId: channelId,
    plaintext: plaintext,
    attachments: const [],
    rootId: rootId,
    alsoToChannel: alsoToChannel,
    scheduledFor: scheduledFor,
  );

  /// Validates attachment count, size limits, and free disk space, copies each
  /// sealed attachment into app storage, seals [plaintext] under [channelId]'s
  /// current key version, persists `outbox.bin` before returning, and kicks
  /// off a flush when online.
  ///
  /// Rolls back any copied attachment files if staging or persistence fails so
  /// partial files are never leaked on disk.
  Future<ChatOutboxEntry> enqueueWithAttachments({
    required int channelId,
    required Uint8List plaintext,
    required List<ChatOutboxStagedAttachment> attachments,
    int? rootId,
    bool alsoToChannel = false,
    DateTime? scheduledFor,
  }) async {
    if (_entries.length >= maxEntries) {
      throw const ChatOutboxFullException();
    }
    if (attachments.length > maxAttachmentsPerMessage) {
      throw ChatOutboxTooManyAttachmentsException(
        maxCount: maxAttachmentsPerMessage,
      );
    }
    var totalNewAttachmentBytes = 0;
    for (final att in attachments) {
      if (att.metadata.sealedSize > maxAttachmentBytes) {
        throw ChatOutboxAttachmentTooLargeException(
          maxBytes: maxAttachmentBytes,
          isWebLimit: isWebStorage,
        );
      }
      totalNewAttachmentBytes += att.metadata.sealedSize;
    }
    if (attachments.isNotEmpty) {
      final checkFreeSpace = _checkFreeSpace;
      if (checkFreeSpace != null) {
        final available = await checkFreeSpace();
        final requiredBytes = totalNewAttachmentBytes + minFreeDiskBytes;
        if (available != null && available < requiredBytes) {
          throw ChatOutboxLowDiskException(
            requiredBytes: requiredBytes,
            availableBytes: available,
          );
        }
      }
      if (_stageAttachment == null) {
        throw StateError('no attachment storage configured for outbox');
      }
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
    final now = _now();
    final normalizedSchedule = scheduledFor?.toUtc();
    final entry = ChatOutboxEntry(
      clientMessageId: _newClientMessageId(),
      channelId: channelId,
      rootId: rootId,
      alsoToChannel: rootId != null && alsoToChannel,
      followUpClientMessageId: rootId != null && alsoToChannel
          ? _newClientMessageId()
          : null,
      attachments: List.unmodifiable([
        for (final att in attachments) att.metadata,
      ]),
      keyVersion: keyVersion,
      ciphertext: ciphertext,
      writtenAt: now,
      scheduledFor: normalizedSchedule,
      state: ChatOutboxState.queued,
    );
    final next = [..._entries, entry];
    if (maxBytes > 0 && ChatOutboxEntry.encodeList(next).length > maxBytes) {
      throw const ChatOutboxFullException();
    }

    final stagedIds = <String>[];
    if (attachments.isNotEmpty) {
      final stage = _stageAttachment!;
      try {
        for (final att in attachments) {
          await stage(att.metadata.id, att.openSealedStream());
          stagedIds.add(att.metadata.id);
        }
      } catch (_) {
        await _deleteAttachmentIds(stagedIds);
        rethrow;
      }
    }

    final previous = _entries;
    _entries = next;
    try {
      await _persist();
    } catch (_) {
      _entries = previous;
      await _deleteAttachmentIds(stagedIds);
      rethrow;
    }
    _syncScheduledDeliveryTimer();
    _notify();
    if (_isOnline() && _isUnlocked() && !_isScheduledInFuture(entry, _now())) {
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
    final initialNow = _now();
    _syncScheduledDeliveryTimer(initialNow);
    if (!_isUnlocked() || !_isOnline() || _authPaused) return;
    final now = _now();
    if (_expireDue(now)) {
      await _persist();
      _notify();
    }
    _syncScheduledDeliveryTimer(now);
    final globalUntil = _globalPauseUntil;
    if (globalUntil != null && now.isBefore(globalUntil)) {
      _scheduleAt(globalUntil);
      return;
    }

    final channels = <int>{};
    for (final entry in _entries) {
      if (entry.state == ChatOutboxState.queued &&
          !_isScheduledInFuture(entry, now)) {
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

  /// Cancels [clientMessageId] and deletes any staged attachment files from
  /// app storage.
  ///
  /// For a [ChatOutboxState.queued] or [ChatOutboxState.failed] entry, removes
  /// it immediately. For a [ChatOutboxState.sending] entry that is still
  /// uploading attachments (before `POST /messages`), signals the upload to
  /// abort, removes the entry, and cleans up staged files so the message is
  /// never posted. Returns false if the entry is missing or its final message
  /// POST is already in flight.
  Future<bool> cancel(String clientMessageId) async {
    final index = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (index < 0) return false;
    final entry = _entries[index];
    if (entry.state == ChatOutboxState.sending) {
      if (!_uploadingAttachmentEntryIds.contains(clientMessageId)) {
        return false;
      }
      _canceledIds.add(clientMessageId);
      _entries = [
        for (var i = 0; i < _entries.length; i++)
          if (i != index) _entries[i],
      ];
      await _persist();
      await _deleteEntryAttachments(entry);
      _syncScheduledDeliveryTimer();
      _notify();
      return true;
    }
    _entries = [
      for (var i = 0; i < _entries.length; i++)
        if (i != index) _entries[i],
    ];
    await _persist();
    await _deleteEntryAttachments(entry);
    _syncScheduledDeliveryTimer();
    _notify();
    return true;
  }

  /// Clears [clientMessageId]'s future `scheduledFor` timestamp and flushes it
  /// immediately when online and unlocked (#5499).
  Future<bool> sendScheduledNow(String clientMessageId) async {
    final index = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (index < 0) return false;
    final entry = _entries[index];
    if (entry.state == ChatOutboxState.sending || entry.scheduledFor == null) {
      return false;
    }
    final updated = entry.copyWith(
      writtenAt: _now(),
      clearScheduledFor: true,
      state: ChatOutboxState.queued,
      clearFailureKind: true,
      attempts: 0,
      clearNextAttemptAt: true,
    );
    _replaceAt(index, updated);
    await _persist();
    _syncScheduledDeliveryTimer();
    _notify();
    if (_isOnline() && _isUnlocked()) {
      unawaited(flush());
    }
    return true;
  }

  /// Removes [clientMessageId] from the outbox without sending it and deletes
  /// any staged attachment files. Does nothing if the entry is currently in
  /// flight ([ChatOutboxState.sending]).
  Future<bool> discard(String clientMessageId) async {
    final index = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (index < 0) return false;
    final entry = _entries[index];
    if (entry.state == ChatOutboxState.sending) return false;
    _entries = [
      for (var i = 0; i < _entries.length; i++)
        if (i != index) _entries[i],
    ];
    await _persist();
    await _deleteEntryAttachments(entry);
    _syncScheduledDeliveryTimer();
    _notify();
    return true;
  }

  /// Edits a waiting ([ChatOutboxState.queued]) or [ChatOutboxState.failed]
  /// entry's plaintext in place without losing its queue slot,
  /// `clientMessageId`, `writtenAt`, or staged attachments (#3702).
  ///
  /// Returns false if the entry is no longer present, is currently
  /// [ChatOutboxState.sending], or its ciphertext cannot be opened. When
  /// [requeueIfFailed] is true and the entry was failed, resets it to
  /// [ChatOutboxState.queued] and kicks off a flush when online.
  Future<bool> editWaiting({
    required String clientMessageId,
    required Uint8List Function(Uint8List currentPlaintext) transformPlaintext,
    bool requeueIfFailed = true,
  }) async {
    final index = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (index < 0) return false;
    final entry = _entries[index];
    if (entry.state == ChatOutboxState.sending) return false;

    final currentPlain = _openCiphertext(
      channelId: entry.channelId,
      keyVersion: entry.keyVersion,
      ciphertext: entry.ciphertext,
      rootId: entry.rootId,
    );
    if (currentPlain == null) return false;

    final Uint8List updatedPlain;
    try {
      updatedPlain = transformPlaintext(currentPlain);
    } finally {
      currentPlain.fillRange(0, currentPlain.length, 0);
    }

    final Uint8List updatedCipher;
    final int targetVersion;
    try {
      final currentVersion = _currentKeyVersion(entry.channelId);
      targetVersion = currentVersion > 0 ? currentVersion : entry.keyVersion;
      updatedCipher = _sealPlaintext(
        channelId: entry.channelId,
        keyVersion: targetVersion,
        plaintext: updatedPlain,
        rootId: entry.rootId,
      );
    } finally {
      updatedPlain.fillRange(0, updatedPlain.length, 0);
    }

    final shouldRequeue =
        entry.state == ChatOutboxState.failed && requeueIfFailed;
    final updated = entry.copyWith(
      keyVersion: targetVersion,
      ciphertext: updatedCipher,
      state: shouldRequeue ? ChatOutboxState.queued : entry.state,
      clearFailureKind: shouldRequeue,
      attempts: shouldRequeue ? 0 : entry.attempts,
      clearNextAttemptAt: shouldRequeue,
    );
    final next = [
      for (var i = 0; i < _entries.length; i++)
        if (i == index) updated else _entries[i],
    ];
    if (maxBytes > 0 && ChatOutboxEntry.encodeList(next).length > maxBytes) {
      throw const ChatOutboxFullException();
    }
    _entries = next;
    await _persist();
    _notify();
    if (shouldRequeue && _isOnline() && _isUnlocked()) {
      unawaited(flush());
    }
    return true;
  }

  /// Decrypts [clientMessageId]'s text for returning to the composer draft
  /// (returning null for stickers or unreadable ciphertext) and removes the
  /// entry and its staged attachments from the outbox. Returns null and leaves
  /// the entry intact if it is currently in flight ([ChatOutboxState.sending]).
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
    await _deleteEntryAttachments(entry);
    _syncScheduledDeliveryTimer();
    _notify();
    return draft;
  }

  /// Removes every entry and staged attachment for [channelId] (used when the
  /// user leaves or loses a channel).
  Future<void> clearChannel(int channelId) async {
    final removed = <ChatOutboxEntry>[];
    final kept = <ChatOutboxEntry>[];
    for (final e in _entries) {
      if (e.channelId == channelId) {
        removed.add(e);
      } else {
        kept.add(e);
      }
    }
    if (removed.isEmpty) return;
    _entries = kept;
    await _persist();
    for (final entry in removed) {
      await _deleteEntryAttachments(entry);
    }
    _syncScheduledDeliveryTimer();
    _notify();
  }

  /// Drops all in-memory state (for example on lock or sign-out). Does not
  /// write to storage; callers wipe storage separately on sign-out.
  void resetMemory() {
    _cancelScheduledFlush?.call();
    _cancelScheduledFlush = null;
    _scheduledFlushAt = null;
    _cancelDeliveryTimer?.call();
    _cancelDeliveryTimer = null;
    _deliveryTimerAt = null;
    _entries = const [];
    _inFlightChannels.clear();
    _uploadingAttachmentEntryIds.clear();
    _canceledIds.clear();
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
    _cancelDeliveryTimer?.call();
    _cancelDeliveryTimer = null;
    _deliveryTimerAt = null;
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
          (e) =>
              e.channelId == channelId &&
              e.state == ChatOutboxState.queued &&
              !_isScheduledInFuture(e, now),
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

        // Check channel key version before uploading/posting; re-encrypt under
        // the newest version with a fresh nonce and the SAME clientMessageId.
        final ensured = await _ensureLatestKey(entry);
        if (_disposed || !_isUnlocked()) return;
        if (ensured == null) {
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

        // Persist sending state before uploading or posting so a crash
        // mid-flight is observable and recovers cleanly to queued on restart.
        entry = _entries[currentIdx].copyWith(
          state: ChatOutboxState.sending,
          clearNextAttemptAt: true,
        );
        _replaceAt(currentIdx, entry);
        await _persist();
        _notify();

        // Upload any staged attachments first, resuming from persisted offsets.
        var reuploadedAfterSweep = false;
        while (true) {
          if (entry.hasAttachments && !entry.allAttachmentsUploaded) {
            final outcome = await _uploadEntryAttachments(entry);
            if (_disposed) return;
            switch (outcome) {
              case _AttachmentUploadOutcome.completed:
                final latestIdx = _entries.indexWhere(
                  (e) => e.clientMessageId == entry.clientMessageId,
                );
                if (latestIdx < 0) break;
                entry = _entries[latestIdx];
              case _AttachmentUploadOutcome.canceled ||
                  _AttachmentUploadOutcome.failedPermanent:
                break;
              case _AttachmentUploadOutcome.heldTransient:
                return;
            }
            if (outcome != _AttachmentUploadOutcome.completed) {
              break;
            }
            if (_canceledIds.remove(entry.clientMessageId)) {
              break;
            }
          }

          final postIdx = _entries.indexWhere(
            (e) => e.clientMessageId == entry.clientMessageId,
          );
          if (postIdx < 0) break;
          entry = _entries[postIdx];

          final postTime = _now();
          final scheduledTarget = entry.scheduledFor;
          final stamper = _stampScheduledPlaintext;
          if (scheduledTarget != null &&
              stamper != null &&
              postTime.difference(scheduledTarget) >= lateScheduleThreshold) {
            final plain = _openCiphertext(
              channelId: entry.channelId,
              keyVersion: entry.keyVersion,
              ciphertext: entry.ciphertext,
              rootId: entry.rootId,
            );
            if (plain != null) {
              late final Uint8List stamped;
              late final bool changed;
              try {
                stamped = stamper(plain, scheduledTarget);
                changed = !_sameBytes(plain, stamped);
              } finally {
                plain.fillRange(0, plain.length, 0);
              }
              try {
                if (changed) {
                  final resealed = _sealPlaintext(
                    channelId: entry.channelId,
                    keyVersion: entry.keyVersion,
                    plaintext: stamped,
                    rootId: entry.rootId,
                  );
                  entry = entry.copyWith(ciphertext: resealed);
                  _replaceAt(postIdx, entry);
                  await _persist();
                }
              } finally {
                stamped.fillRange(0, stamped.length, 0);
              }
            }
          }

          _recordPostTime(postTime);
          try {
            final stored = await _postMessage(
              channelId: entry.channelId,
              keyVersion: entry.keyVersion,
              ciphertext: entry.ciphertext,
              clientMessageId: entry.clientMessageId,
              attachmentIds: entry.hasAttachments ? entry.attachmentIds : null,
              rootId: entry.rootId,
            );
            if (_disposed) return;
            await _completeStored(entry, stored);
            break;
          } catch (error) {
            if (_disposed) return;
            final classified = _classifyError(error, entry);
            // If an unbound attachment was swept on the Quark (> 24h old)
            // before the message posted, reset attachment progress once and
            // re-upload from app storage if the files are still there.
            if (classified.kind ==
                    ChatOutboxErrorClass.attachmentNotFoundOnServer &&
                entry.hasAttachments &&
                !reuploadedAfterSweep) {
              reuploadedAfterSweep = true;
              final allPresent = await _allAttachmentsPresent(entry);
              if (!allPresent) {
                await _failEntry(
                  entry.clientMessageId,
                  ChatOutboxFailureKind.attachmentMissing,
                );
                break;
              }
              final resetIdx = _entries.indexWhere(
                (e) => e.clientMessageId == entry.clientMessageId,
              );
              if (resetIdx < 0) break;
              entry = _entries[resetIdx].copyWith(
                attachments: [
                  for (final a in _entries[resetIdx].attachments)
                    a.copyWith(uploaded: false, uploadedBytes: 0),
                ],
              );
              _replaceAt(resetIdx, entry);
              await _persist();
              _notify();
              continue;
            }
            final shouldContinue = await _handleClassifiedFailure(
              entry.clientMessageId,
              classified,
            );
            if (!shouldContinue) return;
            break;
          }
        }
      }
    } finally {
      _inFlightChannels.remove(channelId);
    }
  }

  Future<_AttachmentUploadOutcome> _uploadEntryAttachments(
    ChatOutboxEntry entry,
  ) async {
    final uploader = _uploadAttachment;
    final openAttachment = _openAttachment;
    if (uploader == null || openAttachment == null) {
      await _failEntry(entry.clientMessageId, ChatOutboxFailureKind.permanent);
      return _AttachmentUploadOutcome.failedPermanent;
    }

    _uploadingAttachmentEntryIds.add(entry.clientMessageId);
    try {
      for (var i = 0; i < entry.attachments.length; i++) {
        if (_disposed) return _AttachmentUploadOutcome.heldTransient;
        if (_canceledIds.contains(entry.clientMessageId)) {
          _canceledIds.remove(entry.clientMessageId);
          return _AttachmentUploadOutcome.canceled;
        }
        final idx = _entries.indexWhere(
          (e) => e.clientMessageId == entry.clientMessageId,
        );
        if (idx < 0) return _AttachmentUploadOutcome.canceled;
        final currentEntry = _entries[idx];
        final att = currentEntry.attachments[i];
        if (att.uploaded) continue;

        final checkSize = _attachmentSize;
        if (checkSize != null) {
          final size = await checkSize(att.id);
          if (_disposed) return _AttachmentUploadOutcome.heldTransient;
          if (_canceledIds.remove(entry.clientMessageId)) {
            return _AttachmentUploadOutcome.canceled;
          }
          if (size == null) {
            await _failEntry(
              entry.clientMessageId,
              ChatOutboxFailureKind.attachmentMissing,
            );
            return _AttachmentUploadOutcome.failedPermanent;
          }
        }

        try {
          final result = await uploader(
            channelId: currentEntry.channelId,
            attachmentId: att.id,
            offset: att.uploadedBytes,
            totalBytes: att.sealedSize,
            openStream: (startOffset) async* {
              final stream = await openAttachment(att.id, start: startOffset);
              if (stream == null) {
                throw ChatOutboxAttachmentMissingException(att.id);
              }
              yield* stream;
            },
            onProgress: (uploadedBytes) async {
              if (_disposed || _canceledIds.contains(entry.clientMessageId)) {
                return;
              }
              await _updateAttachmentProgress(
                entry.clientMessageId,
                att.id,
                uploadedBytes: uploadedBytes,
              );
            },
            isCanceled: () =>
                _disposed || _canceledIds.contains(entry.clientMessageId),
          );
          if (_disposed) return _AttachmentUploadOutcome.heldTransient;
          if (_canceledIds.remove(entry.clientMessageId)) {
            return _AttachmentUploadOutcome.canceled;
          }
          await _updateAttachmentProgress(
            entry.clientMessageId,
            att.id,
            uploadedBytes: result.completed
                ? att.sealedSize
                : result.uploadedBytes,
            uploaded: result.completed,
          );
          if (!result.completed) {
            await _holdTransient(
              entry.clientMessageId,
              const ChatOutboxErrorClassification(
                ChatOutboxErrorClass.transientNetwork,
              ),
            );
            return _AttachmentUploadOutcome.heldTransient;
          }
        } catch (error) {
          if (_disposed) return _AttachmentUploadOutcome.heldTransient;
          if (_canceledIds.remove(entry.clientMessageId)) {
            return _AttachmentUploadOutcome.canceled;
          }
          if (error is ChatOutboxAttachmentMissingException) {
            await _failEntry(
              entry.clientMessageId,
              ChatOutboxFailureKind.attachmentMissing,
            );
            return _AttachmentUploadOutcome.failedPermanent;
          }
          if (error is ChatOutboxLowDiskException) {
            await _failEntry(
              entry.clientMessageId,
              ChatOutboxFailureKind.lowDisk,
            );
            return _AttachmentUploadOutcome.failedPermanent;
          }
          final latestIdx = _entries.indexWhere(
            (e) => e.clientMessageId == entry.clientMessageId,
          );
          if (latestIdx < 0) return _AttachmentUploadOutcome.canceled;
          final classified = _classifyError(error, _entries[latestIdx]);
          if (classified.kind == ChatOutboxErrorClass.attachmentAlreadyExists) {
            await _updateAttachmentProgress(
              entry.clientMessageId,
              att.id,
              uploadedBytes: att.sealedSize,
              uploaded: true,
            );
            continue;
          }
          final shouldContinue = await _handleClassifiedFailure(
            entry.clientMessageId,
            classified,
          );
          return shouldContinue
              ? _AttachmentUploadOutcome.failedPermanent
              : _AttachmentUploadOutcome.heldTransient;
        }
      }
      return _AttachmentUploadOutcome.completed;
    } finally {
      _uploadingAttachmentEntryIds.remove(entry.clientMessageId);
    }
  }

  Future<bool> _allAttachmentsPresent(ChatOutboxEntry entry) async {
    final checkSize = _attachmentSize;
    if (checkSize == null) return true;
    for (final att in entry.attachments) {
      if (await checkSize(att.id) == null) return false;
    }
    return true;
  }

  Future<void> _updateAttachmentProgress(
    String clientMessageId,
    String attachmentId, {
    required int uploadedBytes,
    bool? uploaded,
  }) async {
    final idx = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (idx < 0) return;
    final entry = _entries[idx];
    var changed = false;
    final nextAttachments = [
      for (final a in entry.attachments)
        if (a.id == attachmentId)
          () {
            final clamped = uploadedBytes.clamp(0, a.sealedSize);
            final nextUploaded = uploaded ?? a.uploaded;
            if (clamped != a.uploadedBytes || nextUploaded != a.uploaded) {
              changed = true;
            }
            return a.copyWith(uploadedBytes: clamped, uploaded: nextUploaded);
          }()
        else
          a,
    ];
    if (!changed) return;
    _replaceAt(idx, entry.copyWith(attachments: nextAttachments));
    await _persist();
    _notify();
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
        await _holdTransient(entry.clientMessageId, classified);
      }
      return null;
    }
    if (_disposed || !_isUnlocked()) return null;
    if (_isChannelWaiting(entry.channelId) ||
        _hasKeyMismatch(entry.channelId)) {
      return null;
    }
    final latestIdx = _entries.indexWhere(
      (e) => e.clientMessageId == entry.clientMessageId,
    );
    if (latestIdx < 0) return null;
    final current = _entries[latestIdx];
    if (latestVersion > current.keyVersion) {
      final plain = _openCiphertext(
        channelId: current.channelId,
        keyVersion: current.keyVersion,
        ciphertext: current.ciphertext,
        rootId: current.rootId,
      );
      if (plain == null) {
        // Without the old key we cannot re-encrypt; post what we have and let
        // the Quark decide (or return the stored row on a lost-ack retry).
        return current;
      }
      final updatedCiphertext = _sealPlaintext(
        channelId: current.channelId,
        keyVersion: latestVersion,
        plaintext: plain,
        rootId: current.rootId,
      );
      final updated = current.copyWith(
        keyVersion: latestVersion,
        ciphertext: updatedCiphertext,
      );
      final idx = _entries.indexWhere(
        (e) => e.clientMessageId == current.clientMessageId,
      );
      if (idx >= 0) {
        _replaceAt(idx, updated);
        await _persist();
      }
      return updated;
    }
    return current;
  }

  Future<void> _completeStored(ChatOutboxEntry entry, Object? stored) async {
    final idx = _entries.indexWhere(
      (e) => e.clientMessageId == entry.clientMessageId,
    );
    if (idx < 0) return;
    final storedEntry = _entries[idx];

    ChatOutboxEntry? followUp;
    if (storedEntry.alsoToChannel &&
        storedEntry.rootId != null &&
        storedEntry.followUpClientMessageId != null) {
      final plain = _openCiphertext(
        channelId: storedEntry.channelId,
        keyVersion: storedEntry.keyVersion,
        ciphertext: storedEntry.ciphertext,
        rootId: storedEntry.rootId,
      );
      if (plain != null) {
        final followUpPlain = _buildFollowUpPlaintext(
          plain,
          storedEntry.rootId!,
        );
        final version = _currentKeyVersion(storedEntry.channelId);
        final useVersion = version > 0 ? version : storedEntry.keyVersion;
        final followUpCipher = _sealPlaintext(
          channelId: storedEntry.channelId,
          keyVersion: useVersion,
          plaintext: followUpPlain,
        );
        followUp = ChatOutboxEntry(
          clientMessageId: storedEntry.followUpClientMessageId!,
          channelId: storedEntry.channelId,
          keyVersion: useVersion,
          ciphertext: followUpCipher,
          writtenAt: storedEntry.writtenAt,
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
    await _deleteEntryAttachments(storedEntry);
    _onStored?.call(storedEntry, stored);
    _notify();
  }

  /// Handles a classified failure. Returns true when this channel's queue
  /// should advance immediately to the next queued entry (permanent failure),
  /// false when the channel must hold (transient failure).
  Future<bool> _handleClassifiedFailure(
    String clientMessageId,
    ChatOutboxErrorClassification classified,
  ) async {
    final idx = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (idx < 0) return false;
    final entry = _entries[idx];
    switch (classified.kind) {
      case ChatOutboxErrorClass.permanent ||
          ChatOutboxErrorClass.attachmentNotFoundOnServer:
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
      case ChatOutboxErrorClass.attachmentAlreadyExists:
        return false;
      case ChatOutboxErrorClass.transientNetwork ||
          ChatOutboxErrorClass.transientServer ||
          ChatOutboxErrorClass.transientAuth ||
          ChatOutboxErrorClass.transientGlobalRateLimit ||
          ChatOutboxErrorClass.transientChannelSlowMode:
        await _holdTransient(entry.clientMessageId, classified);
        return false;
    }
  }

  Future<void> _holdTransient(
    String clientMessageId,
    ChatOutboxErrorClassification classified,
  ) async {
    final idx = _entries.indexWhere(
      (e) => e.clientMessageId == clientMessageId,
    );
    if (idx < 0) return;
    // Always read the latest entry so persisted attachment progress is kept.
    final entry = _entries[idx];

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
          ChatOutboxErrorClass.permanentChannelGone ||
          ChatOutboxErrorClass.attachmentAlreadyExists ||
          ChatOutboxErrorClass.attachmentNotFoundOnServer:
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

  Future<void> _deleteEntryAttachments(ChatOutboxEntry entry) async {
    if (!entry.hasAttachments) return;
    await _deleteAttachmentIds(entry.attachmentIds);
  }

  Future<void> _deleteAttachmentIds(Iterable<String> ids) async {
    final deleteAttachment = _deleteAttachment;
    if (deleteAttachment == null) return;
    for (final id in ids) {
      await deleteAttachment(id);
    }
  }

  Future<void> _sweepOrphanAttachments() async {
    final lister = _listAttachments;
    final deleteAttachment = _deleteAttachment;
    if (lister == null || deleteAttachment == null) return;
    final referenced = <String>{
      for (final entry in _entries) ...entry.attachmentIds,
    };
    final stored = await lister();
    if (_disposed) return;
    for (final id in stored) {
      if (!referenced.contains(id)) {
        await deleteAttachment(id);
      }
    }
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

  bool _isExpired(ChatOutboxEntry entry, DateTime now) {
    final scheduled = entry.scheduledFor;
    final baseline = scheduled != null && scheduled.isAfter(entry.writtenAt)
        ? scheduled
        : entry.writtenAt;
    if (now.isBefore(baseline)) return false;
    return now.difference(baseline) >= expiry;
  }

  bool _isScheduledInFuture(ChatOutboxEntry entry, DateTime now) =>
      entry.scheduledFor != null && now.isBefore(entry.scheduledFor!);

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _syncScheduledDeliveryTimer([DateTime? currentNow]) {
    if (_disposed) return;
    final now = currentNow ?? _now();
    DateTime? earliest;
    for (final entry in _entries) {
      if (entry.state != ChatOutboxState.queued) continue;
      final target = entry.scheduledFor;
      if (target != null && now.isBefore(target)) {
        if (earliest == null || target.isBefore(earliest)) {
          earliest = target;
        }
      }
    }
    if (earliest == null) {
      _cancelDeliveryTimer?.call();
      _cancelDeliveryTimer = null;
      _deliveryTimerAt = null;
      return;
    }
    if (_deliveryTimerAt == earliest && _cancelDeliveryTimer != null) return;
    _cancelDeliveryTimer?.call();
    _deliveryTimerAt = earliest;
    final delay = earliest.difference(now);
    _cancelDeliveryTimer = _schedule(
      delay.isNegative ? Duration.zero : delay,
      () {
        _cancelDeliveryTimer = null;
        _deliveryTimerAt = null;
        if (!_disposed) unawaited(flush());
      },
    );
  }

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

enum _AttachmentUploadOutcome {
  completed,
  canceled,
  failedPermanent,
  heldTransient,
}
