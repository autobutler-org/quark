import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/utils/chat_outbox_engine.dart';

/// Deterministic fake error for pure-Dart outbox engine tests.
class _FakeError implements Exception {
  const _FakeError(this.classification);
  final ChatOutboxErrorClassification classification;
}

/// Fake server that deduplicates messages by `(channelId, clientMessageId)`
/// and stores attachments by `attachmentId`, matching `internal/chat/`.
class _FakeServer {
  int _nextId = 1;
  final List<
    ({
      int id,
      int channelId,
      int keyVersion,
      String clientMessageId,
      List<String> attachmentIds,
      int? rootId,
      Uint8List ciphertext,
    })
  >
  stored = [];
  final List<
    ({
      int channelId,
      int keyVersion,
      String clientMessageId,
      List<String> attachmentIds,
      int? rootId,
      Uint8List ciphertext,
    })
  >
  attempts = [];

  /// Completed attachments stored on the fake server (`attachmentId -> bytes`).
  final Map<String, Uint8List> attachments = {};

  /// Partial attachment buffers received across resumable upload attempts.
  final Map<String, BytesBuilder> partialAttachments = {};

  /// Recorded attachment upload attempts `(channelId, attachmentId, offset)`.
  final List<({int channelId, String attachmentId, int offset})>
  uploadAttempts = [];

  /// Optional fault injector invoked before storing or responding to a POST.
  /// Return `'acceptThenDrop'` to store the message and then throw a transient
  /// network error (lost HTTP acknowledgment).
  Object? Function(int channelId, String clientMessageId, int attemptIndex)?
  faultFor;

  /// Optional fault injector for attachment uploads.
  /// - Return `int` >= 0 to accept that many bytes from the stream, report
  ///   progress, and throw a transient network error (interrupted upload).
  /// - Return `'acceptThenDrop'` to commit the attachment on the server and
  ///   then throw a transient network error (lost upload ACK).
  /// - Return `_FakeError` to throw immediately.
  Object? Function(int channelId, String attachmentId, int attemptIndex)?
  uploadFaultFor;

  /// Whether POST validates that every `attachmentId` exists on the server.
  bool enforceAttachmentBinding = false;

  Future<ChatOutboxUploadResult> uploadAttachment({
    required int channelId,
    required String attachmentId,
    required int offset,
    required int totalBytes,
    required Stream<List<int>> Function(int startOffset) openStream,
    required Future<void> Function(int uploadedBytes) onProgress,
    required bool Function() isCanceled,
  }) async {
    final attemptIndex = uploadAttempts
        .where(
          (a) => a.channelId == channelId && a.attachmentId == attachmentId,
        )
        .length;
    uploadAttempts.add((
      channelId: channelId,
      attachmentId: attachmentId,
      offset: offset,
    ));

    if (attachments.containsKey(attachmentId)) {
      throw const _FakeError(
        ChatOutboxErrorClassification(
          ChatOutboxErrorClass.attachmentAlreadyExists,
        ),
      );
    }

    final fault = uploadFaultFor?.call(channelId, attachmentId, attemptIndex);
    if (fault is _FakeError) {
      throw fault;
    }

    final buffer = offset == 0
        ? (partialAttachments[attachmentId] = BytesBuilder())
        : partialAttachments.putIfAbsent(attachmentId, BytesBuilder.new);
    final interruptAfter = fault is int ? fault : null;
    var receivedThisAttempt = 0;

    await for (final chunk in openStream(offset)) {
      if (isCanceled()) {
        return ChatOutboxUploadResult(
          uploadedBytes: offset + receivedThisAttempt,
          completed: false,
        );
      }
      if (interruptAfter != null &&
          receivedThisAttempt + chunk.length >= interruptAfter) {
        final take = interruptAfter - receivedThisAttempt;
        if (take > 0) {
          buffer.add(chunk.sublist(0, take));
          receivedThisAttempt += take;
          await onProgress(offset + receivedThisAttempt);
        }
        throw const _FakeError(
          ChatOutboxErrorClassification(ChatOutboxErrorClass.transientNetwork),
        );
      }
      buffer.add(chunk);
      receivedThisAttempt += chunk.length;
      await onProgress(offset + receivedThisAttempt);
    }

    final completedBytes = buffer.takeBytes();
    partialAttachments.remove(attachmentId);
    attachments[attachmentId] = completedBytes;

    if (fault == 'acceptThenDrop') {
      throw const _FakeError(
        ChatOutboxErrorClassification(ChatOutboxErrorClass.transientNetwork),
      );
    }
    return ChatOutboxUploadResult(
      uploadedBytes: completedBytes.length,
      completed: true,
    );
  }

  Future<Object?> post({
    required int channelId,
    required int keyVersion,
    required Uint8List ciphertext,
    required String clientMessageId,
    List<String>? attachmentIds,
    int? rootId,
  }) async {
    final ids = List<String>.unmodifiable(attachmentIds ?? const []);
    final attemptIndex = attempts
        .where(
          (a) =>
              a.channelId == channelId && a.clientMessageId == clientMessageId,
        )
        .length;
    attempts.add((
      channelId: channelId,
      keyVersion: keyVersion,
      clientMessageId: clientMessageId,
      attachmentIds: ids,
      rootId: rootId,
      ciphertext: Uint8List.fromList(ciphertext),
    ));

    final fault = faultFor?.call(channelId, clientMessageId, attemptIndex);
    if (fault is _FakeError) {
      throw fault;
    }

    // Deduplicate by (channelId, clientMessageId), returning existing row
    // (HTTP 200 OK) without storing a duplicate.
    final existing = stored
        .where(
          (m) =>
              m.channelId == channelId && m.clientMessageId == clientMessageId,
        )
        .firstOrNull;
    if (existing == null && enforceAttachmentBinding) {
      for (final id in ids) {
        if (!attachments.containsKey(id)) {
          throw const _FakeError(
            ChatOutboxErrorClassification(
              ChatOutboxErrorClass.attachmentNotFoundOnServer,
            ),
          );
        }
      }
    }
    final row =
        existing ??
        (() {
          final created = (
            id: _nextId++,
            channelId: channelId,
            keyVersion: keyVersion,
            clientMessageId: clientMessageId,
            attachmentIds: ids,
            rootId: rootId,
            ciphertext: Uint8List.fromList(ciphertext),
          );
          stored.add(created);
          return created;
        })();

    if (fault == 'acceptThenDrop') {
      throw const _FakeError(
        ChatOutboxErrorClassification(ChatOutboxErrorClass.transientNetwork),
      );
    }
    return row;
  }
}

/// Deterministic in-memory harness for [ChatOutboxEngine].
class _Harness {
  _Harness({
    _FakeServer? server,
    Uint8List? persistedBytes,
    Map<String, Uint8List>? stagedAttachments,
    this.maxEntries = 200,
    this.maxBytes = 4 << 20,
    this.maxAttachmentBytes = 4 << 30,
    this.maxAttachmentsPerMessage = 10,
    this.minFreeDiskBytes = 64 << 20,
    this.maxPostsPerSecond = 5,
    this.availableSpaceBytes,
  }) : server = server ?? _FakeServer(),
       _persisted = persistedBytes,
       stagedAttachments = stagedAttachments ?? {};

  final _FakeServer server;
  final Map<String, Uint8List> stagedAttachments;
  final int maxEntries;
  final int maxBytes;
  final int maxAttachmentBytes;
  final int maxAttachmentsPerMessage;
  final int minFreeDiskBytes;
  final int maxPostsPerSecond;
  int? availableSpaceBytes;

  /// Optional fault invoked while copying an attachment to app storage.
  void Function(String attachmentId)? stageFaultFor;

  Uint8List? _persisted;
  Uint8List? get persistedBytes => _persisted;

  DateTime clock = DateTime.utc(2026, 12, 24, 12, 0, 0);
  bool online = true;
  bool unlocked = true;
  final Map<int, int> keyVersions = {1: 1, 2: 1};
  final Set<int> waitingChannels = {};
  final Set<int> mismatchChannels = {};
  int _nonceCounter = 0;
  int _idCounter = 0;
  final int _chunkSize = 16;

  final List<({DateTime fireAt, void Function() callback, bool canceled})>
  _timers = [];
  final List<(ChatOutboxEntry, Object?)> storedCallbacks = [];
  int changes = 0;

  /// Encodes `v<keyVersion>|r<rootId>|n<nonce>|<plain>` so tests can verify
  /// key version, rootId AAD binding, and fresh nonces without FFI.
  Uint8List seal({
    required int channelId,
    required int keyVersion,
    required Uint8List plaintext,
    int? rootId,
  }) {
    final nonce = ++_nonceCounter;
    final header = 'c$channelId|v$keyVersion|r${rootId ?? 0}|n$nonce|';
    return Uint8List.fromList([...utf8.encode(header), ...plaintext]);
  }

  Uint8List? open({
    required int channelId,
    required int keyVersion,
    required Uint8List ciphertext,
    int? rootId,
  }) {
    final text = utf8.decode(ciphertext);
    final parts = text.split('|');
    if (parts.length < 5) return null;
    if (parts[0] != 'c$channelId' ||
        parts[1] != 'v$keyVersion' ||
        parts[2] != 'r${rootId ?? 0}') {
      return null;
    }
    final payload = parts.sublist(4).join('|');
    return Uint8List.fromList(utf8.encode(payload));
  }

  String decodeStoredText(Uint8List ciphertext) {
    final text = utf8.decode(ciphertext);
    final parts = text.split('|');
    return parts.sublist(4).join('|');
  }

  ChatOutboxEngine createEngine({
    Future<int> Function(int channelId)? ensureKeys,
    Future<void> Function(List<ChatOutboxEntry> entries)? saveOverride,
    ChatOutboxUploadAttachmentFn? uploadAttachmentOverride,
  }) => ChatOutboxEngine(
    sealPlaintext: seal,
    openCiphertext: open,
    postMessage: server.post,
    ensureKeys: ensureKeys ?? (channelId) async => keyVersions[channelId] ?? 1,
    currentKeyVersion: (channelId) => keyVersions[channelId] ?? 1,
    classifyError: (error, _) => error is _FakeError
        ? error.classification
        : const ChatOutboxErrorClassification(ChatOutboxErrorClass.permanent),
    loadEntries: () async =>
        _persisted == null ? const [] : ChatOutboxEntry.decodeList(_persisted!),
    saveEntries:
        saveOverride ??
        (entries) async {
          _persisted = ChatOutboxEntry.encodeList(entries);
        },
    buildFollowUpPlaintext: (branchPlain, rootId) => Uint8List.fromList(
      utf8.encode('quote:$rootId:${utf8.decode(branchPlain)}'),
    ),
    extractDraftText: (plain) {
      final text = utf8.decode(plain);
      return text.startsWith('[sticker]') ? null : text;
    },
    uploadAttachment: uploadAttachmentOverride ?? server.uploadAttachment,
    checkFreeSpace: () async => availableSpaceBytes,
    stageAttachment: (attachmentId, stream) async {
      stageFaultFor?.call(attachmentId);
      final builder = BytesBuilder();
      await for (final chunk in stream) {
        builder.add(chunk);
      }
      stagedAttachments[attachmentId] = builder.takeBytes();
    },
    attachmentSize: (attachmentId) async =>
        stagedAttachments[attachmentId]?.length,
    openAttachment: (attachmentId, {int start = 0}) async {
      final bytes = stagedAttachments[attachmentId];
      if (bytes == null) return null;
      Stream<List<int>> chunks() async* {
        for (var i = start; i < bytes.length; i += _chunkSize) {
          final end = i + _chunkSize < bytes.length
              ? i + _chunkSize
              : bytes.length;
          yield bytes.sublist(i, end);
        }
      }

      return chunks();
    },
    deleteAttachment: (attachmentId) async {
      stagedAttachments.remove(attachmentId);
    },
    listAttachments: () async => stagedAttachments.keys.toList(),
    isChannelWaiting: waitingChannels.contains,
    hasKeyMismatch: mismatchChannels.contains,
    isOnline: () => online,
    isUnlocked: () => unlocked,
    now: () => clock,
    randomFraction: () => 1.0,
    newClientMessageId: () => 'cid_${++_idCounter}',
    schedule: (delay, callback) {
      final fireAt = clock.add(delay);
      final record = (fireAt: fireAt, callback: callback, canceled: false);
      _timers.add(record);
      return () {
        final idx = _timers.indexOf(record);
        if (idx >= 0) {
          _timers[idx] = (
            fireAt: record.fireAt,
            callback: record.callback,
            canceled: true,
          );
        }
      };
    },
    onStored: (entry, stored) => storedCallbacks.add((entry, stored)),
    onChanged: () => changes++,
    maxEntries: maxEntries,
    maxBytes: maxBytes,
    maxAttachmentBytes: maxAttachmentBytes,
    maxAttachmentsPerMessage: maxAttachmentsPerMessage,
    minFreeDiskBytes: minFreeDiskBytes,
    maxPostsPerSecond: maxPostsPerSecond,
  );

  /// Advances the fake clock by [delta] and fires every due timer.
  Future<void> advance(Duration delta) async {
    clock = clock.add(delta);
    while (true) {
      final dueIndex = _timers.indexWhere(
        (t) => !t.canceled && !t.fireAt.isAfter(clock),
      );
      if (dueIndex < 0) break;
      final timer = _timers.removeAt(dueIndex);
      timer.callback();
      // Let any async flush spawned by the timer settle.
      await Future<void>.delayed(Duration.zero);
    }
  }
}

Uint8List _bytes(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  test(
    'queues offline, persists across restart, and flushes in compose order',
    () async {
      final h = _Harness()..online = false;
      final first = h.createEngine();

      final e1 = await first.enqueue(channelId: 1, plaintext: _bytes('one'));
      final e2 = await first.enqueue(channelId: 1, plaintext: _bytes('two'));
      final e3 = await first.enqueue(channelId: 1, plaintext: _bytes('three'));

      expect(first.entries.map((e) => e.state), [
        ChatOutboxState.queued,
        ChatOutboxState.queued,
        ChatOutboxState.queued,
      ]);
      expect(h.server.stored, isEmpty);
      first.dispose();

      // Simulate cold app restart over the persisted bytes.
      final restarted = h.createEngine();
      await restarted.hydrate();
      expect(restarted.entries.map((e) => e.clientMessageId), [
        e1.clientMessageId,
        e2.clientMessageId,
        e3.clientMessageId,
      ]);
      expect(
        restarted.entries.every((e) => e.state == ChatOutboxState.queued),
        isTrue,
      );

      // Reconnect and flush.
      h.online = true;
      await restarted.flush();

      expect(restarted.entries, isEmpty);
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['one', 'two', 'three'],
      );
      expect(h.server.stored.map((m) => m.clientMessageId).toList(), [
        e1.clientMessageId,
        e2.clientMessageId,
        e3.clientMessageId,
      ]);
      restarted.dispose();
    },
  );

  test(
    'crash in the middle resets sending entry to queued and avoids duplicates',
    () async {
      final h = _Harness();
      final gate = Completer<void>();
      var postStarted = false;

      // Custom engine where we simulate an app kill right after the entry is
      // persisted as `sending` and the server has already stored it.
      final engine1 = ChatOutboxEngine(
        sealPlaintext: h.seal,
        openCiphertext: h.open,
        postMessage:
            ({
              required channelId,
              required keyVersion,
              required ciphertext,
              required clientMessageId,
              attachmentIds,
              rootId,
            }) async {
              postStarted = true;
              // Server receives and stores the message before the phone dies.
              await h.server.post(
                channelId: channelId,
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                clientMessageId: clientMessageId,
                attachmentIds: attachmentIds,
                rootId: rootId,
              );
              await gate.future;
              return null;
            },
        ensureKeys: (_) async => 1,
        currentKeyVersion: (_) => 1,
        classifyError: (_, _) => const ChatOutboxErrorClassification(
          ChatOutboxErrorClass.transientNetwork,
        ),
        loadEntries: () async => const [],
        saveEntries: (entries) async {
          h._persisted = ChatOutboxEntry.encodeList(entries);
        },
        buildFollowUpPlaintext: (p, _) => p,
        extractDraftText: utf8.decode,
        now: () => h.clock,
      );

      final entry = await engine1.enqueue(
        channelId: 1,
        plaintext: _bytes('crash-mid-flight'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(postStarted, isTrue);

      // Persisted file has the entry in `sending` when the app is killed.
      final onDisk = ChatOutboxEntry.decodeList(h.persistedBytes!);
      expect(onDisk.single.state, ChatOutboxState.sending);
      expect(h.server.stored, hasLength(1));
      engine1.dispose();

      // App restarts over the same persisted bytes.
      final engine2 = h.createEngine();
      await engine2.hydrate();
      expect(engine2.entries.single.state, ChatOutboxState.queued);
      expect(engine2.entries.single.clientMessageId, entry.clientMessageId);

      // Flush replays the same clientMessageId; server answers 200 OK with the
      // already-stored row and creates zero duplicates.
      await engine2.flush();
      expect(engine2.entries, isEmpty);
      expect(h.server.stored, hasLength(1));
      expect(h.server.attempts, hasLength(2));
      expect(h.server.attempts.map((a) => a.clientMessageId).toSet(), {
        entry.clientMessageId,
      });
      engine2.dispose();
    },
  );

  test(
    'lost acknowledgment (acceptThenDrop) retries without duplicating',
    () async {
      final h = _Harness()..online = false;
      h.server.faultFor = (_, _, attempt) =>
          attempt == 0 ? 'acceptThenDrop' : null;
      final engine = h.createEngine();

      final e1 = await engine.enqueue(channelId: 1, plaintext: _bytes('hello'));
      h.online = true;
      await engine.flush();

      // Server stored it on attempt 0, response dropped -> entry stays queued.
      expect(h.server.stored, hasLength(1));
      expect(engine.entries.single.state, ChatOutboxState.queued);
      expect(engine.entries.single.attempts, 1);

      // Backoff fires -> retry reuses exact clientMessageId -> single row.
      await h.advance(const Duration(seconds: 2));
      expect(engine.entries, isEmpty);
      expect(h.server.stored, hasLength(1));
      expect(h.server.stored.single.clientMessageId, e1.clientMessageId);
      expect(h.server.attempts, hasLength(2));
      engine.dispose();
    },
  );

  test(
    'transient failure on message 2 holds message 3 so order never flips',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      await engine.enqueue(channelId: 1, plaintext: _bytes('first'));
      final e2 = await engine.enqueue(
        channelId: 1,
        plaintext: _bytes('second'),
      );
      await engine.enqueue(channelId: 1, plaintext: _bytes('third'));

      h.server.faultFor = (_, cid, attempt) {
        if (cid == e2.clientMessageId && attempt == 0) {
          return const _FakeError(
            ChatOutboxErrorClassification(ChatOutboxErrorClass.transientServer),
          );
        }
        return null;
      };

      h.online = true;
      await engine.flush();

      // Only message 1 landed; message 2 and 3 are both held in queued order.
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['first'],
      );
      expect(engine.entries.map((e) => e.state), [
        ChatOutboxState.queued,
        ChatOutboxState.queued,
      ]);

      // Advance past backoff -> message 2 succeeds, then message 3.
      await h.advance(const Duration(seconds: 2));
      expect(engine.entries, isEmpty);
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['first', 'second', 'third'],
      );
      engine.dispose();
    },
  );

  test(
    'permanent failure on message 2 skips to message 3 and retry does not duplicate 1 or 3',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      await engine.enqueue(channelId: 1, plaintext: _bytes('first'));
      final e2 = await engine.enqueue(
        channelId: 1,
        plaintext: _bytes('too-big'),
      );
      await engine.enqueue(channelId: 1, plaintext: _bytes('third'));

      var failSecond = true;
      h.server.faultFor = (_, cid, _) {
        if (cid == e2.clientMessageId && failSecond) {
          return const _FakeError(
            ChatOutboxErrorClassification(
              ChatOutboxErrorClass.permanent,
              failureKind: ChatOutboxFailureKind.tooLong,
            ),
          );
        }
        return null;
      };

      h.online = true;
      await engine.flush();

      // Messages 1 and 3 stored once; message 2 is failed with tooLong.
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['first', 'third'],
      );
      expect(engine.entries, hasLength(1));
      expect(engine.entries.single.clientMessageId, e2.clientMessageId);
      expect(engine.entries.single.state, ChatOutboxState.failed);
      expect(engine.entries.single.failureKind, ChatOutboxFailureKind.tooLong);

      // Retrying message 2 delivers only it; 1 and 3 are never duplicated.
      failSecond = false;
      await engine.retry(e2.clientMessageId);
      await Future<void>.delayed(Duration.zero);

      expect(engine.entries, isEmpty);
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['first', 'third', 'too-big'],
      );
      engine.dispose();
    },
  );

  test(
    '404 channel gone fails every entry for that channel without stalling another channel',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      await engine.enqueue(channelId: 1, plaintext: _bytes('gone-1'));
      await engine.enqueue(channelId: 1, plaintext: _bytes('gone-2'));
      await engine.enqueue(channelId: 2, plaintext: _bytes('alive'));

      h.server.faultFor = (channelId, _, _) => channelId == 1
          ? const _FakeError(
              ChatOutboxErrorClassification(
                ChatOutboxErrorClass.permanentChannelGone,
                failureKind: ChatOutboxFailureKind.channelGone,
              ),
            )
          : null;

      h.online = true;
      await engine.flush();

      // Channel 2 delivered cleanly; channel 1 made only 1 request and failed
      // both entries as channelGone.
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['alive'],
      );
      expect(h.server.attempts.where((a) => a.channelId == 1), hasLength(1));
      expect(engine.entries, hasLength(2));
      expect(
        engine.entries.every(
          (e) =>
              e.state == ChatOutboxState.failed &&
              e.failureKind == ChatOutboxFailureKind.channelGone,
        ),
        isTrue,
      );
      engine.dispose();
    },
  );

  test(
    'slow-mode 429 holds only its channel while rate-limit 429 pauses all channels',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      final ch1 = await engine.enqueue(channelId: 1, plaintext: _bytes('slow'));
      await engine.enqueue(channelId: 2, plaintext: _bytes('fast'));

      h.server.faultFor = (channelId, _, attempt) {
        if (channelId == 1 && attempt == 0) {
          return const _FakeError(
            ChatOutboxErrorClassification(
              ChatOutboxErrorClass.transientChannelSlowMode,
              retryAfter: Duration(seconds: 15),
            ),
          );
        }
        return null;
      };

      h.online = true;
      await engine.flush();

      // Channel 2 delivered immediately; channel 1 held for 15 seconds.
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['fast'],
      );
      expect(engine.entries.single.clientMessageId, ch1.clientMessageId);
      expect(engine.entries.single.state, ChatOutboxState.queued);

      await h.advance(const Duration(seconds: 10));
      expect(engine.entries, hasLength(1));

      await h.advance(const Duration(seconds: 5));
      expect(engine.entries, isEmpty);
      expect(
        h.server.stored.map((m) => h.decodeStoredText(m.ciphertext)).toList(),
        ['fast', 'slow'],
      );

      // Now verify global rate-limit 429 (no Retry-After) pauses every channel.
      h.online = false;
      final g1 = await engine.enqueue(channelId: 1, plaintext: _bytes('g1'));
      h.server.faultFor = (channelId, cid, attempt) {
        if (cid == g1.clientMessageId && attempt == 0) {
          return const _FakeError(
            ChatOutboxErrorClassification(
              ChatOutboxErrorClass.transientGlobalRateLimit,
            ),
          );
        }
        return null;
      };

      h.online = true;
      await engine.flush();
      expect(engine.entries, hasLength(1));

      // Enqueuing on channel 2 while globally paused must also hold until the
      // global backoff expires.
      await engine.enqueue(channelId: 2, plaintext: _bytes('g2'));
      await engine.flush();
      expect(engine.entries, hasLength(2));

      // After backoff elapses, both channels flush.
      await h.advance(const Duration(seconds: 2));
      expect(engine.entries, isEmpty);
      expect(h.server.stored, hasLength(4));
      engine.dispose();
    },
  );

  test(
    '401 auth pause holds all queues without discarding until cleared',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      await engine.enqueue(channelId: 1, plaintext: _bytes('secret'));
      h.server.faultFor = (_, _, attempt) => attempt == 0
          ? const _FakeError(
              ChatOutboxErrorClassification(ChatOutboxErrorClass.transientAuth),
            )
          : null;

      h.online = true;
      await engine.flush();

      expect(engine.isAuthPaused, isTrue);
      expect(engine.entries.single.state, ChatOutboxState.queued);

      // Normal flush stays paused until clearPauses (re-auth/reconnect).
      await engine.flush();
      expect(h.server.stored, isEmpty);

      await engine.flush(clearPauses: true);
      expect(engine.isAuthPaused, isFalse);
      expect(engine.entries, isEmpty);
      expect(h.server.stored, hasLength(1));
      engine.dispose();
    },
  );

  test('respects global 5 posts/second rate-limiter headroom cap', () async {
    final h = _Harness(maxPostsPerSecond: 5)..online = false;
    final engine = h.createEngine();

    for (var i = 1; i <= 7; i++) {
      await engine.enqueue(channelId: 1, plaintext: _bytes('m$i'));
    }

    h.online = true;
    await engine.flush();

    // Exactly 5 posted in the first second; 2 remain queued for the next window.
    expect(h.server.stored, hasLength(5));
    expect(engine.entries, hasLength(2));

    await h.advance(const Duration(seconds: 1));
    expect(h.server.stored, hasLength(7));
    expect(engine.entries, isEmpty);
    engine.dispose();
  });

  test(
    're-encrypts queued message under rotated key version with fresh nonce and same clientMessageId',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      final queued = await engine.enqueue(
        channelId: 1,
        plaintext: _bytes('before rotation'),
      );
      expect(queued.keyVersion, 1);
      final originalCiphertext = Uint8List.fromList(queued.ciphertext);

      // Channel key rotates to version 2 while offline.
      h.keyVersions[1] = 2;
      h.online = true;
      await engine.flush();

      expect(engine.entries, isEmpty);
      expect(h.server.stored, hasLength(1));
      final posted = h.server.stored.single;
      expect(posted.clientMessageId, queued.clientMessageId);
      expect(posted.keyVersion, 2);
      expect(posted.ciphertext, isNot(originalCiphertext));
      expect(h.decodeStoredText(posted.ciphertext), 'before rotation');
      engine.dispose();
    },
  );

  test(
    'branch reply with alsoToChannel atomically enqueues channel copy with pre-assigned id',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      final branchEntry = await engine.enqueue(
        channelId: 1,
        rootId: 42,
        alsoToChannel: true,
        plaintext: _bytes('side note'),
      );
      expect(branchEntry.followUpClientMessageId, isNotNull);
      expect(
        branchEntry.followUpClientMessageId,
        isNot(branchEntry.clientMessageId),
      );

      // Lose ack on the branch reply first, then succeed on retry.
      h.server.faultFor = (_, cid, attempt) =>
          cid == branchEntry.clientMessageId && attempt == 0
          ? 'acceptThenDrop'
          : null;

      h.online = true;
      await engine.flush();
      expect(h.server.stored, hasLength(1));

      await h.advance(const Duration(seconds: 2));
      expect(engine.entries, isEmpty);
      expect(h.server.stored, hasLength(2));
      expect(h.server.stored[0].clientMessageId, branchEntry.clientMessageId);
      expect(h.server.stored[0].rootId, 42);
      expect(
        h.server.stored[1].clientMessageId,
        branchEntry.followUpClientMessageId,
      );
      expect(h.server.stored[1].rootId, isNull);
      expect(
        h.decodeStoredText(h.server.stored[1].ciphertext),
        'quote:42:side note',
      );
      engine.dispose();
    },
  );

  test(
    'holds flush while channel is waiting for key or has key mismatch',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      await engine.enqueue(channelId: 1, plaintext: _bytes('hold me'));
      h.mismatchChannels.add(1);
      h.online = true;
      await engine.flush();
      expect(h.server.stored, isEmpty);
      expect(engine.entries.single.state, ChatOutboxState.queued);

      h.mismatchChannels.remove(1);
      h.waitingChannels.add(1);
      await engine.flush();
      expect(h.server.stored, isEmpty);

      h.waitingChannels.remove(1);
      await engine.flush();
      expect(h.server.stored, hasLength(1));
      expect(engine.entries, isEmpty);
      engine.dispose();
    },
  );

  test(
    'expires entries older than 7 days to failed and lets Retry/Copy-to-draft/Discard act cleanly',
    () async {
      final h = _Harness()..online = false;
      final engine = h.createEngine();

      final stale = await engine.enqueue(
        channelId: 1,
        plaintext: _bytes('old'),
      );
      final sticker = await engine.enqueue(
        channelId: 1,
        plaintext: _bytes('[sticker]cat'),
      );
      final draftable = await engine.enqueue(
        channelId: 1,
        plaintext: _bytes('edit me'),
      );

      // Copy to draft returns text for normal messages, null for stickers, and
      // deletes the entry in both cases.
      expect(await engine.takeForDraft(draftable.clientMessageId), 'edit me');
      expect(await engine.takeForDraft(sticker.clientMessageId), isNull);
      expect(engine.entries, hasLength(1));

      // Advance 7 days -> hydrate/flush marks entry failed with expired.
      h.clock = h.clock.add(const Duration(days: 7));
      h.online = true;
      await engine.flush();

      expect(h.server.stored, isEmpty);
      expect(engine.entries.single.state, ChatOutboxState.failed);
      expect(engine.entries.single.failureKind, ChatOutboxFailureKind.expired);

      // User taps Retry -> resets writtenAt and sends once.
      await engine.retry(stale.clientMessageId);
      await Future<void>.delayed(Duration.zero);
      expect(engine.entries, isEmpty);
      expect(h.server.stored, hasLength(1));
      engine.dispose();
    },
  );

  test('re-seals with a fresh nonce when retrying a 409 conflict', () async {
    final h = _Harness()..online = false;
    final engine = h.createEngine();

    final e = await engine.enqueue(channelId: 1, plaintext: _bytes('nonce'));
    final firstCipher = Uint8List.fromList(e.ciphertext);
    var failOnce = true;
    h.server.faultFor = (_, _, _) => failOnce
        ? const _FakeError(
            ChatOutboxErrorClassification(
              ChatOutboxErrorClass.permanent,
              failureKind: ChatOutboxFailureKind.conflict,
            ),
          )
        : null;

    h.online = true;
    await engine.flush();
    expect(engine.entries.single.failureKind, ChatOutboxFailureKind.conflict);

    failOnce = false;
    await engine.retry(e.clientMessageId);
    await Future<void>.delayed(Duration.zero);
    expect(engine.entries, isEmpty);
    expect(h.server.stored.single.ciphertext, isNot(firstCipher));
    expect(h.server.stored.single.clientMessageId, e.clientMessageId);
    engine.dispose();
  });

  test('enforces maxEntries and maxBytes caps', () async {
    final h = _Harness(maxEntries: 2)..online = false;
    final engine = h.createEngine();

    await engine.enqueue(channelId: 1, plaintext: _bytes('1'));
    await engine.enqueue(channelId: 1, plaintext: _bytes('2'));
    await expectLater(
      () => engine.enqueue(channelId: 1, plaintext: _bytes('3')),
      throwsA(isA<ChatOutboxFullException>()),
    );
    expect(engine.entries, hasLength(2));
    engine.dispose();

    final tight = _Harness(maxBytes: 128)..online = false;
    final tightEngine = tight.createEngine();
    await expectLater(
      () => tightEngine.enqueue(channelId: 1, plaintext: _bytes('x' * 200)),
      throwsA(isA<ChatOutboxFullException>()),
    );
    expect(tightEngine.entries, isEmpty);
    tightEngine.dispose();
  });

  group('offline attachments with fakes', () {
    String attId(int n) => n.toRadixString(16).padLeft(64, 'a');

    ChatOutboxStagedAttachment stagedFile(
      String id,
      Uint8List sealed, {
      String name = 'photo.jpg',
      String mime = 'image/jpeg',
    }) => ChatOutboxStagedAttachment(
      metadata: ChatOutboxAttachment(
        id: id,
        name: name,
        mime: mime,
        size: sealed.length,
        sealedSize: sealed.length,
      ),
      openSealedStream: () => Stream.value(sealed),
    );

    test(
      'interrupted upload persists offset, holds channel, and resumes on reconnect',
      () async {
        final h = _Harness()..online = false;
        h.server.enforceAttachmentBinding = true;
        final engine = h.createEngine();

        final payload = Uint8List.fromList(List.generate(64, (i) => i));
        final id = attId(1);
        final first = await engine.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('beach photo'),
          attachments: [stagedFile(id, payload)],
        );
        final second = await engine.enqueue(
          channelId: 1,
          plaintext: _bytes('sent after photo'),
        );

        expect(h.stagedAttachments[id], payload);
        expect(first.attachments.single.uploadedBytes, 0);

        // First flush interrupts after 32 of 64 bytes.
        h.server.uploadFaultFor = (_, _, attempt) => attempt == 0 ? 32 : null;
        h.online = true;
        await engine.flush();

        // Channel held in order: second message did not overtake, and 32 bytes
        // are persisted on the first entry.
        expect(h.server.stored, isEmpty);
        expect(engine.entries, hasLength(2));
        expect(engine.entries.first.state, ChatOutboxState.queued);
        expect(engine.entries.first.attachments.single.uploadedBytes, 32);
        expect(engine.entries.first.attachments.single.uploaded, isFalse);

        // Reconnect resumes from byte 32 and delivers both messages in order.
        await engine.flush(clearPauses: true);

        expect(engine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);
        expect(h.server.attachments[id], payload);
        expect(h.server.uploadAttempts.map((a) => a.offset).toList(), [0, 32]);
        expect(h.server.stored.map((m) => m.clientMessageId).toList(), [
          first.clientMessageId,
          second.clientMessageId,
        ]);
        expect(h.server.stored.first.attachmentIds, [id]);
        engine.dispose();
      },
    );

    test(
      'app killed mid-upload recovers on restart, skips finished files, and resumes partial file',
      () async {
        final server = _FakeServer()..enforceAttachmentBinding = true;
        final h1 = _Harness(server: server)..online = false;
        final engine1 = h1.createEngine();

        final file1 = Uint8List.fromList(List.generate(32, (i) => i + 1));
        final file2 = Uint8List.fromList(List.generate(64, (i) => i + 100));
        final id1 = attId(10);
        final id2 = attId(11);

        final queued = await engine1.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('two photos'),
          attachments: [
            stagedFile(id1, file1, name: 'one.jpg'),
            stagedFile(id2, file2, name: 'two.jpg'),
          ],
        );

        // Simulate app kill right after file1 finishes and file2 hits 32 bytes.
        final killGate = Completer<void>();
        server.uploadFaultFor = (_, attachmentId, _) => null;
        final engine1Interrupted = h1.createEngine(
          uploadAttachmentOverride:
              ({
                required channelId,
                required attachmentId,
                required offset,
                required totalBytes,
                required openStream,
                required onProgress,
                required isCanceled,
              }) async {
                if (attachmentId == id1) {
                  return server.uploadAttachment(
                    channelId: channelId,
                    attachmentId: attachmentId,
                    offset: offset,
                    totalBytes: totalBytes,
                    openStream: openStream,
                    onProgress: onProgress,
                    isCanceled: isCanceled,
                  );
                }
                // Feed half of file2 into server partial buffer, persist
                // progress, then hang as if the OS killed the process.
                final partial = server.partialAttachments.putIfAbsent(
                  attachmentId,
                  BytesBuilder.new,
                );
                partial.add(file2.sublist(0, 32));
                await onProgress(32);
                await killGate.future;
                return const ChatOutboxUploadResult(
                  uploadedBytes: 32,
                  completed: false,
                );
              },
        );
        await engine1Interrupted.hydrate();
        h1.online = true;
        unawaited(engine1Interrupted.flush());
        // Let file1 upload and file2 persist progress at 32 bytes.
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(
          engine1Interrupted.entries.single.state,
          ChatOutboxState.sending,
        );
        expect(
          engine1Interrupted.entries.single.attachments[0].uploaded,
          isTrue,
        );
        expect(
          engine1Interrupted.entries.single.attachments[1].uploadedBytes,
          32,
        );
        engine1Interrupted.dispose();
        engine1.dispose();

        // Add an unreferenced orphan attachment file to verify hydrate sweeps
        // orphans without touching referenced staged files.
        final orphanId = attId(99);
        h1.stagedAttachments[orphanId] = Uint8List.fromList([9, 9, 9]);

        // Cold restart over the exact persisted outbox bytes & staged files.
        final h2 = _Harness(
          server: server,
          persistedBytes: h1.persistedBytes,
          stagedAttachments: h1.stagedAttachments,
        )..online = false;
        final engine2 = h2.createEngine();
        await engine2.hydrate();

        expect(h2.stagedAttachments.containsKey(orphanId), isFalse);
        expect(h2.stagedAttachments.containsKey(id2), isTrue);
        expect(engine2.entries.single.state, ChatOutboxState.queued);
        expect(engine2.entries.single.attachments[0].uploaded, isTrue);
        expect(engine2.entries.single.attachments[1].uploadedBytes, 32);

        // Reconnect: file1 is skipped, file2 resumes from byte 32, message
        // posts once with both attachment ids.
        h2.online = true;
        await engine2.flush();

        expect(engine2.entries, isEmpty);
        expect(h2.stagedAttachments, isEmpty);
        expect(server.attachments[id1], file1);
        expect(server.attachments[id2], file2);
        expect(
          server.uploadAttempts.where((a) => a.attachmentId == id1).length,
          1,
        );
        expect(
          server.uploadAttempts
              .where((a) => a.attachmentId == id2)
              .map((a) => a.offset)
              .toList(),
          [32],
        );
        expect(server.stored.single.clientMessageId, queued.clientMessageId);
        expect(server.stored.single.attachmentIds, [id1, id2]);
        engine2.dispose();
      },
    );

    test(
      'duplicate on retry: lost upload ACK (409) and lost POST ACK (200) store once',
      () async {
        final h = _Harness()..online = false;
        h.server.enforceAttachmentBinding = true;
        final engine = h.createEngine();

        final payload = Uint8List.fromList(List.generate(40, (i) => i));
        final id = attId(20);
        final queued = await engine.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('receipt'),
          attachments: [stagedFile(id, payload, name: 'receipt.pdf')],
        );

        // Attempt 0: upload commits on server, then ACK drops.
        // Attempt 0 of POST: message commits on server, then ACK drops.
        h.server.uploadFaultFor = (_, _, attempt) =>
            attempt == 0 ? 'acceptThenDrop' : null;
        h.server.faultFor = (_, _, attempt) =>
            attempt == 0 ? 'acceptThenDrop' : null;

        h.online = true;
        await engine.flush();
        // Upload committed on server but client didn't see ACK, so held queued.
        expect(h.server.attachments[id], payload);
        expect(engine.entries.single.attachments.single.uploaded, isFalse);

        // Reconnect: retry hits 409 (already exists -> marked uploaded), then
        // POST commits on server and drops ACK.
        await engine.flush(clearPauses: true);
        expect(h.server.stored, hasLength(1));
        expect(engine.entries.single.attachments.single.uploaded, isTrue);

        // Reconnect again: attachment upload is skipped (already uploaded),
        // POST replays same clientMessageId -> 200 OK dedup, staged file wiped.
        final uploadCountBeforeReplay = h.server.uploadAttempts.length;
        await engine.flush(clearPauses: true);

        expect(h.server.uploadAttempts.length, uploadCountBeforeReplay);
        expect(engine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);
        expect(h.server.stored, hasLength(1));
        expect(h.server.stored.single.clientMessageId, queued.clientMessageId);
        expect(h.server.stored.single.attachmentIds, [id]);
        engine.dispose();
      },
    );

    test(
      'removed attachment fails permanently with attachmentMissing without blocking later messages',
      () async {
        final h = _Harness()..online = false;
        final engine = h.createEngine();

        final id = attId(30);
        final withMissing = await engine.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('vanished file'),
          attachments: [
            stagedFile(id, Uint8List.fromList([1, 2, 3, 4])),
          ],
        );
        final laterText = await engine.enqueue(
          channelId: 1,
          plaintext: _bytes('still goes through'),
        );

        // Simulate the staged file being deleted from app storage while offline.
        h.stagedAttachments.remove(id);

        h.online = true;
        await engine.flush();

        // First entry fails permanently with attachmentMissing; second message
        // still sends cleanly!
        expect(h.server.uploadAttempts, isEmpty);
        expect(h.server.stored.map((m) => m.clientMessageId).toList(), [
          laterText.clientMessageId,
        ]);
        expect(engine.entries, hasLength(1));
        expect(
          engine.entries.single.clientMessageId,
          withMissing.clientMessageId,
        );
        expect(engine.entries.single.state, ChatOutboxState.failed);
        expect(
          engine.entries.single.failureKind,
          ChatOutboxFailureKind.attachmentMissing,
        );
        engine.dispose();
      },
    );

    test(
      'low disk rejects enqueue before writing and rolls back mid-copy disk full',
      () async {
        final h = _Harness(minFreeDiskBytes: 1000, availableSpaceBytes: 1020)
          ..online = false;
        final engine = h.createEngine();

        // 50 bytes + 1000 headroom = 1050 > 1020 available -> refused cleanly.
        final id1 = attId(40);
        await expectLater(
          () => engine.enqueueWithAttachments(
            channelId: 1,
            plaintext: _bytes('too tight'),
            attachments: [stagedFile(id1, Uint8List(50))],
          ),
          throwsA(isA<ChatOutboxLowDiskException>()),
        );
        expect(engine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);

        // Sufficient free space reported up front, but disk fills on file 2 of 2:
        // file 1 must be rolled back from app storage.
        h.availableSpaceBytes = 10000;
        final id2 = attId(41);
        final id3 = attId(42);
        h.stageFaultFor = (id) {
          if (id == id3) throw const ChatOutboxLowDiskException();
        };
        await expectLater(
          () => engine.enqueueWithAttachments(
            channelId: 1,
            plaintext: _bytes('two files'),
            attachments: [
              stagedFile(id2, Uint8List(20), name: 'a.jpg'),
              stagedFile(id3, Uint8List(20), name: 'b.jpg'),
            ],
          ),
          throwsA(isA<ChatOutboxLowDiskException>()),
        );
        expect(engine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);
        engine.dispose();
      },
    );

    test(
      'enforces attachment count and per-attachment size limits before staging',
      () async {
        final h = _Harness(
          maxAttachmentBytes: 64,
          maxAttachmentsPerMessage: 2,
          minFreeDiskBytes: 0,
        )..online = false;
        final engine = h.createEngine();

        await expectLater(
          () => engine.enqueueWithAttachments(
            channelId: 1,
            plaintext: _bytes('huge'),
            attachments: [stagedFile(attId(50), Uint8List(65))],
          ),
          throwsA(isA<ChatOutboxAttachmentTooLargeException>()),
        );
        await expectLater(
          () => engine.enqueueWithAttachments(
            channelId: 1,
            plaintext: _bytes('too many'),
            attachments: [
              stagedFile(attId(51), Uint8List(10)),
              stagedFile(attId(52), Uint8List(10)),
              stagedFile(attId(53), Uint8List(10)),
            ],
          ),
          throwsA(isA<ChatOutboxTooManyAttachmentsException>()),
        );
        expect(engine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);
        engine.dispose();
      },
    );

    test(
      're-uploads swept unbound attachment once when POST gets 404 attachment not found',
      () async {
        final h = _Harness()..online = false;
        h.server.enforceAttachmentBinding = true;
        final engine = h.createEngine();

        final payload = Uint8List.fromList([7, 8, 9, 10]);
        final id = attId(60);
        await engine.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('waited 25 hours'),
          attachments: [stagedFile(id, payload)],
        );

        // Simulate upload completing, then server sweeping the unbound file
        // before POST arrives.
        var sweptOnce = false;
        h.server.faultFor = (_, _, _) {
          if (!sweptOnce) {
            sweptOnce = true;
            h.server.attachments.remove(id);
          }
          return null;
        };

        h.online = true;
        await engine.flush();

        expect(engine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);
        expect(h.server.uploadAttempts.length, 2);
        expect(h.server.stored, hasLength(1));
        expect(h.server.stored.single.attachmentIds, [id]);
        engine.dispose();
      },
    );

    test(
      'cancel removes queued or uploading attachment entry and deletes staged files',
      () async {
        final h = _Harness()..online = false;
        final engine = h.createEngine();

        final idQueued = attId(70);
        final queued = await engine.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('cancel while waiting'),
          attachments: [stagedFile(idQueued, Uint8List(24))],
        );
        expect(await engine.cancel(queued.clientMessageId), isTrue);
        expect(engine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);

        // Cancel mid-upload: upload stops before POST /messages fires and
        // staged file is deleted.
        final idUploading = attId(71);
        final uploadStarted = Completer<void>();
        final releaseUpload = Completer<void>();
        final uploadingEngine = h.createEngine(
          uploadAttachmentOverride:
              ({
                required channelId,
                required attachmentId,
                required offset,
                required totalBytes,
                required openStream,
                required onProgress,
                required isCanceled,
              }) async {
                uploadStarted.complete();
                await releaseUpload.future;
                return ChatOutboxUploadResult(
                  uploadedBytes: 0,
                  completed: !isCanceled(),
                );
              },
        );
        final uploading = await uploadingEngine.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('cancel mid-upload'),
          attachments: [stagedFile(idUploading, Uint8List(32))],
        );
        h.online = true;
        final flushFuture = uploadingEngine.flush();
        await uploadStarted.future;

        expect(
          uploadingEngine.isUploadingAttachments(uploading.clientMessageId),
          isTrue,
        );
        expect(await uploadingEngine.cancel(uploading.clientMessageId), isTrue);
        releaseUpload.complete();
        await flushFuture;

        expect(uploadingEngine.entries, isEmpty);
        expect(h.stagedAttachments, isEmpty);
        expect(h.server.stored, isEmpty);
        uploadingEngine.dispose();
        engine.dispose();
      },
    );

    test(
      'editWaiting updates text in place preserving queue slot, clientMessageId, and attachments',
      () async {
        final h = _Harness()..online = false;
        h.server.enforceAttachmentBinding = true;
        final engine = h.createEngine();

        final id = attId(80);
        final payload = Uint8List.fromList([5, 6, 7, 8]);
        final first = await engine.enqueueWithAttachments(
          channelId: 1,
          plaintext: _bytes('old caption'),
          attachments: [stagedFile(id, payload, name: 'doc.pdf')],
        );
        final second = await engine.enqueue(
          channelId: 1,
          plaintext: _bytes('second message'),
        );

        final edited = await engine.editWaiting(
          clientMessageId: first.clientMessageId,
          transformPlaintext: (_) => _bytes('updated caption'),
        );
        expect(edited, isTrue);
        expect(engine.entries.first.clientMessageId, first.clientMessageId);
        expect(engine.entries.first.writtenAt, first.writtenAt);
        expect(engine.entries.first.attachmentIds, [id]);
        expect(engine.entries[1].clientMessageId, second.clientMessageId);

        // Flush sends updated caption in original slot #1 with attachment intact.
        h.online = true;
        await engine.flush();

        expect(engine.entries, isEmpty);
        expect(h.server.stored.map((m) => m.clientMessageId).toList(), [
          first.clientMessageId,
          second.clientMessageId,
        ]);
        expect(
          h.decodeStoredText(h.server.stored.first.ciphertext),
          'updated caption',
        );
        expect(h.server.stored.first.attachmentIds, [id]);
        engine.dispose();
      },
    );
  });
}
