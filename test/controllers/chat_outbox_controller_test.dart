import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/chat_outbox_engine.dart';
import 'package:quark/utils/chat_outbox_storage.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// In-memory [ChatOutboxStorage] for deterministic controller tests.
class _MemoryOutboxStorage implements ChatOutboxStorage {
  _MemoryOutboxStorage();

  @override
  bool get isWeb => false;

  final Map<(String, int), String> keys = {};
  final Map<(String, int), Uint8List> data = {};
  final List<String> forgotten = [];

  @override
  Future<String?> readKey(String host, int userId) async =>
      keys[(host, userId)];

  @override
  Future<void> writeKey(String host, int userId, String value) async {
    keys[(host, userId)] = value;
  }

  @override
  Future<Uint8List?> read(String host, int userId) async =>
      data[(host, userId)];

  @override
  Future<bool> write(String host, int userId, Uint8List sealed) async {
    data[(host, userId)] = Uint8List.fromList(sealed);
    return true;
  }

  @override
  Future<void> forget(String host, int userId) async {
    forgotten.add('$host:$userId');
    keys.remove((host, userId));
    data.remove((host, userId));
  }

  @override
  Future<void> forgetHost(String host) async {
    keys.removeWhere((k, _) => k.$1 == host);
    data.removeWhere((k, _) => k.$1 == host);
  }
}

void main() {
  test(
    'queues offline with Waiting to send and flushes in order on reconnect',
    () async {
      final storage = _MemoryOutboxStorage();
      final connectionMode = ValueNotifier<ConnectionMode?>(
        ConnectionMode.offline,
      );
      final keyChanges = ChangeNotifier();
      final sessionChanges = ValueNotifier<String?>('tok');
      final reconnects = StreamController<void>.broadcast();
      final now = DateTime.utc(2026, 12, 24, 15, 0);
      final posted = <(int, String, String)>[];
      var nextId = 100;

      final controller = ChatOutboxController(
        storage: storage,
        connectionMode: () => connectionMode.value,
        connectionChanges: connectionMode,
        keyChanges: keyChanges,
        sessionChanges: sessionChanges,
        sessionToken: () => sessionChanges.value,
        reconnects: reconnects.stream,
        ensureKeys: (_) async => false,
        currentVersion: (_) => 1,
        now: () => now,
        sealPlaintext:
            ({
              required channelId,
              required keyVersion,
              required plaintext,
              rootId,
            }) => Uint8List.fromList(plaintext),
        openCiphertext:
            ({
              required channelId,
              required keyVersion,
              required ciphertext,
              rootId,
            }) => Uint8List.fromList(ciphertext),
        postMessage:
            (
              channelId,
              keyVersion,
              ciphertext, {
              clientMessageId,
              rootId,
            }) async {
              final text = utf8.decode(ciphertext);
              posted.add((channelId, clientMessageId!, text));
              return ChatMessage(
                id: nextId++,
                channelId: channelId,
                authorId: 7,
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                createdAt: now,
                rootId: rootId,
              );
            },
        observeLifecycle: false,
      );
      addTearDown(() async {
        controller.dispose();
        connectionMode.dispose();
        keyChanges.dispose();
        sessionChanges.dispose();
        await reconnects.close();
      });

      controller.start();
      final stored = <ChatMessage>[];
      final sub = controller.storedMessages.listen(stored.add);
      addTearDown(sub.cancel);

      final first = await controller.enqueueText(
        channelId: 1,
        text: 'leaving now',
      );
      final second = await controller.enqueueText(
        channelId: 1,
        text: 'see you soon',
      );

      expect(controller.pendingCount, 2);
      expect(posted, isEmpty);

      final item = controller.itemFor(first);
      expect(item.state, ChatOutboxItemState.queued);
      expect(item.statusLabel, Errors.chatOutboxWaiting);
      expect(item.text, 'leaving now');
      expect(item.canCopyToDraft, isTrue);

      // Paused view when a member has a key mismatch.
      final paused = controller.itemFor(first, keyMismatchNames: const ['Bob']);
      expect(paused.state, ChatOutboxItemState.paused);
      expect(
        paused.statusLabel,
        "Paused until you review Bob's encryption key.",
      );

      // Transition from offline -> local triggers automatic flush.
      connectionMode.value = ConnectionMode.local;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.pendingCount, 0);
      expect(posted.map((p) => (p.$1, p.$2, p.$3)).toList(), [
        (1, first.clientMessageId, 'leaving now'),
        (1, second.clientMessageId, 'see you soon'),
      ]);
      expect(stored.map((m) => m.id).toList(), [100, 101]);
    },
  );

  test(
    'classifies slow-mode 429 vs global 429, 401, 404, 413, and unreachable',
    () {
      final channelEntry = ChatOutboxEntry(
        clientMessageId: 'cid-1',
        channelId: 1,
        keyVersion: 1,
        ciphertext: Uint8List(48),
        writtenAt: DateTime.utc(2026, 12, 24),
      );
      final branchEntry = ChatOutboxEntry(
        clientMessageId: 'cid-2',
        channelId: 1,
        rootId: 9,
        keyVersion: 1,
        ciphertext: Uint8List(48),
        writtenAt: DateTime.utc(2026, 12, 24),
      );

      expect(
        ChatOutboxController.classifySendError(
          http.ClientException('offline'),
          channelEntry,
        ).kind,
        ChatOutboxErrorClass.transientNetwork,
      );
      expect(
        ChatOutboxController.classifySendError(
          const UnauthorizedException(),
          channelEntry,
        ).kind,
        ChatOutboxErrorClass.transientAuth,
      );
      final slowMode = ChatOutboxController.classifySendError(
        const ChatPostException(429, retryAfter: Duration(seconds: 20)),
        channelEntry,
      );
      expect(slowMode.kind, ChatOutboxErrorClass.transientChannelSlowMode);
      expect(slowMode.retryAfter, const Duration(seconds: 20));

      expect(
        ChatOutboxController.classifySendError(
          const ChatPostException(429),
          channelEntry,
        ).kind,
        ChatOutboxErrorClass.transientGlobalRateLimit,
      );
      expect(
        ChatOutboxController.classifySendError(
          const ChatPostException(503),
          channelEntry,
        ).kind,
        ChatOutboxErrorClass.transientServer,
      );

      final tooLong = ChatOutboxController.classifySendError(
        const ChatPostException(413),
        channelEntry,
      );
      expect(tooLong.kind, ChatOutboxErrorClass.permanent);
      expect(tooLong.failureKind, ChatOutboxFailureKind.tooLong);

      final forbidden = ChatOutboxController.classifySendError(
        const ChatPostException(403),
        channelEntry,
      );
      expect(forbidden.kind, ChatOutboxErrorClass.permanent);
      expect(forbidden.failureKind, ChatOutboxFailureKind.noPermission);

      final channelGone = ChatOutboxController.classifySendError(
        const ChatPostException(404, serverMessage: 'channel not found'),
        channelEntry,
      );
      expect(channelGone.kind, ChatOutboxErrorClass.permanentChannelGone);
      expect(channelGone.failureKind, ChatOutboxFailureKind.channelGone);

      final missingRoot = ChatOutboxController.classifySendError(
        const ChatPostException(404, serverMessage: 'message not found'),
        branchEntry,
      );
      expect(missingRoot.kind, ChatOutboxErrorClass.permanent);
      expect(missingRoot.failureKind, ChatOutboxFailureKind.permanent);

      final conflict = ChatOutboxController.classifySendError(
        const ChatPostException(409),
        channelEntry,
      );
      expect(conflict.kind, ChatOutboxErrorClass.permanent);
      expect(conflict.failureKind, ChatOutboxFailureKind.conflict);
    },
  );

  test('Errors provides plain-language copy for every outbox failure kind', () {
    expect(
      Errors.chatOutboxFailure(ChatOutboxFailureKind.tooLong),
      Errors.chatMessageTooLong,
    );
    expect(
      Errors.chatOutboxFailure(ChatOutboxFailureKind.noPermission),
      "You can't send messages in this channel anymore.",
    );
    expect(
      Errors.chatOutboxFailure(ChatOutboxFailureKind.channelGone),
      'This channel is no longer available.',
    );
    expect(
      Errors.chatOutboxFailure(ChatOutboxFailureKind.expired),
      'This message waited too long to send.',
    );
    expect(
      Errors.chatOutboxFailure(ChatOutboxFailureKind.permanent),
      "Couldn't send this message.",
    );
    expect(
      Errors.message(const ChatOutboxFullException(), 'send the message'),
      Errors.chatOutboxFull,
    );
    expect(
      Errors.message(
        const ChatPostException(429, serverMessage: 'slow mode is on'),
        'send the message',
      ),
      'Slow mode is on.',
    );
  });
}
