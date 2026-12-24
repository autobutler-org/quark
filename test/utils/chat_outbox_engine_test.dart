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

/// Fake server that deduplicates by `(channelId, clientMessageId)` the way
/// PostgreSQL's unique index and `repeatedPost` do in `internal/chat/service.go`.
class _FakeServer {
  int _nextId = 1;
  final List<
    ({
      int id,
      int channelId,
      int keyVersion,
      String clientMessageId,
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
      int? rootId,
      Uint8List ciphertext,
    })
  >
  attempts = [];

  /// Optional fault injector invoked before storing or responding.
  /// Return `'acceptThenDrop'` to store the message and then throw a transient
  /// network error (lost HTTP acknowledgment).
  Object? Function(int channelId, String clientMessageId, int attemptIndex)?
  faultFor;

  Future<Object?> post({
    required int channelId,
    required int keyVersion,
    required Uint8List ciphertext,
    required String clientMessageId,
    int? rootId,
  }) async {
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
    final row =
        existing ??
        (() {
          final created = (
            id: _nextId++,
            channelId: channelId,
            keyVersion: keyVersion,
            clientMessageId: clientMessageId,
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
    this.maxEntries = 200,
    this.maxBytes = 4 << 20,
    this.maxPostsPerSecond = 5,
  }) : server = server ?? _FakeServer(),
       _persisted = persistedBytes;

  final _FakeServer server;
  final int maxEntries;
  final int maxBytes;
  final int maxPostsPerSecond;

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
              rootId,
            }) async {
              postStarted = true;
              // Server receives and stores the message before the phone dies.
              await h.server.post(
                channelId: channelId,
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                clientMessageId: clientMessageId,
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
}
