import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/utils/chat_outbox_engine.dart';
import 'package:quark/utils/chat_outbox_storage.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// In-memory [ChatOutboxStorage] for deterministic controller tests.
class _MemoryOutboxStorage implements ChatOutboxStorage {
  _MemoryOutboxStorage({this.freeBytes});

  @override
  bool get isWeb => false;

  int? freeBytes;
  final Map<(String, int), String> keys = {};
  final Map<(String, int), Uint8List> data = {};
  final Map<(String, int, String), Uint8List> attachments = {};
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
  Future<int?> availableSpaceBytes() async => freeBytes;

  @override
  Future<bool> writeAttachment(
    String host,
    int userId,
    String attachmentId,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder();
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    attachments[(host, userId, attachmentId)] = builder.takeBytes();
    return true;
  }

  @override
  Future<int?> attachmentSize(
    String host,
    int userId,
    String attachmentId,
  ) async => attachments[(host, userId, attachmentId)]?.length;

  @override
  Future<Stream<List<int>>?> openAttachment(
    String host,
    int userId,
    String attachmentId, {
    int start = 0,
  }) async {
    final bytes = attachments[(host, userId, attachmentId)];
    if (bytes == null) return null;
    final clamped = start.clamp(0, bytes.length);
    return Stream.value(bytes.sublist(clamped));
  }

  @override
  Future<void> deleteAttachment(
    String host,
    int userId,
    String attachmentId,
  ) async {
    attachments.remove((host, userId, attachmentId));
  }

  @override
  Future<List<String>> listAttachmentIds(String host, int userId) async => [
    for (final key in attachments.keys)
      if (key.$1 == host && key.$2 == userId) key.$3,
  ];

  @override
  Future<void> forget(String host, int userId) async {
    forgotten.add('$host:$userId');
    keys.remove((host, userId));
    data.remove((host, userId));
    attachments.removeWhere((k, _) => k.$1 == host && k.$2 == userId);
  }

  @override
  Future<void> forgetHost(String host) async {
    keys.removeWhere((k, _) => k.$1 == host);
    data.removeWhere((k, _) => k.$1 == host);
    attachments.removeWhere((k, _) => k.$1 == host);
  }
}

void main() {
  test(
    'queues offline with Waiting to send, edits while waiting, cancels, and records Sent delivery marks',
    () async {
      final storage = _MemoryOutboxStorage();
      final connectionMode = ValueNotifier<ConnectionMode?>(
        ConnectionMode.offline,
      );
      final keyChanges = ChangeNotifier();
      final sessionChanges = ValueNotifier<String?>('tok');
      final reconnects = StreamController<void>.broadcast();
      var now = DateTime.utc(2026, 12, 24, 15, 0);
      final posted = <(int, String, String, List<String>?)>[];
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
              attachmentIds,
              rootId,
            }) async {
              final text = utf8.decode(ciphertext);
              posted.add((channelId, clientMessageId!, text, attachmentIds));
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
        text: 'will be canceled',
      );

      expect(controller.pendingCount, 2);
      expect(posted, isEmpty);

      // Edit first message in place while waiting.
      expect(
        await controller.editWaiting(
          clientMessageId: first.clientMessageId,
          text: 'leaving in 5 minutes',
        ),
        isTrue,
      );
      // Cancel second message while waiting.
      expect(await controller.cancel(second.clientMessageId), isTrue);
      expect(controller.pendingCount, 1);

      final item = controller.itemFor(controller.entries.single);
      expect(item.state, ChatOutboxItemState.queued);
      expect(item.statusLabel, Errors.chatOutboxWaiting);
      expect(item.text, 'leaving in 5 minutes');
      expect(item.canEdit, isTrue);
      expect(item.canCopyToDraft, isTrue);

      // Paused view when a member has a key mismatch.
      final paused = controller.itemFor(
        controller.entries.single,
        keyMismatchNames: const ['Bob'],
      );
      expect(paused.state, ChatOutboxItemState.paused);
      expect(
        paused.statusLabel,
        "Paused until you review Bob's encryption key.",
      );

      // Reconnect after 30 seconds -> Sent delivery mark.
      now = now.add(const Duration(seconds: 30));
      connectionMode.value = ConnectionMode.local;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.pendingCount, 0);
      expect(posted.map((p) => (p.$1, p.$2, p.$3)).toList(), [
        (1, first.clientMessageId, 'leaving in 5 minutes'),
      ]);
      expect(stored.map((m) => m.id).toList(), [100]);
      expect(controller.deliveryLabelFor(100), Errors.chatOutboxSent);

      // A delayed send (> 1 minute) records Written ... · Sent ...
      connectionMode.value = ConnectionMode.offline;
      final delayed = await controller.enqueueText(
        channelId: 1,
        text: 'through the tunnel',
      );
      now = now.add(const Duration(minutes: 10));
      connectionMode.value = ConnectionMode.local;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.deliveryLabelFor(101), startsWith('Written '));
      expect(controller.deliveryLabelFor(101), contains(' · Sent '));
      expect(posted.last.$2, delayed.clientMessageId);
    },
  );

  test(
    'queues attachments offline with free-space check, edits caption in place, and uploads on reconnect',
    () async {
      final storage = _MemoryOutboxStorage(freeBytes: 512);
      final connectionMode = ValueNotifier<ConnectionMode?>(
        ConnectionMode.offline,
      );
      final keyChanges = ChangeNotifier();
      final sessionChanges = ValueNotifier<String?>('tok');
      final reconnects = StreamController<void>.broadcast();
      final now = DateTime.utc(2026, 12, 24, 16, 0);
      final uploaded = <String, Uint8List>{};
      final postedAttachments = <List<String>?>[];
      var nextAtt = 1;
      var nextMsgId = 200;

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
        minFreeDiskBytes: 256,
        maxAttachmentBytes: 200,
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
        sealAttachment: (input) async {
          final id = (nextAtt++).toRadixString(16).padLeft(64, 'c');
          final sealed = Uint8List.fromList(input.bytes);
          return ChatOutboxSealedAttachment(
            descriptor: AttachmentDescriptor(
              id: id,
              key: Uint8List(32),
              nonce: Uint8List(16),
              name: input.name,
              mime: input.mime,
              size: input.bytes.length,
            ),
            sealedSize: sealed.length,
            openSealedStream: () => Stream.value(sealed),
          );
        },
        putAttachment: (channelId, id, body) async {
          final builder = BytesBuilder();
          if (body is Stream<List<int>>) {
            await for (final chunk in body) {
              builder.add(chunk);
            }
          } else if (body is List<int>) {
            builder.add(body);
          }
          final bytes = builder.takeBytes();
          uploaded[id] = bytes;
          return bytes.length;
        },
        postMessage:
            (
              channelId,
              keyVersion,
              ciphertext, {
              clientMessageId,
              attachmentIds,
              rootId,
            }) async {
              postedAttachments.add(attachmentIds);
              return ChatMessage(
                id: nextMsgId++,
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

      // Low disk (512 < 300? wait: check maxAttachmentBytes first, then low disk):
      // 180 bytes plaintext -> sealed ~196 <= 200, and 196 + 256 = 452 <= 512.
      // Reduce freeBytes below headroom to verify ChatOutboxLowDiskException.
      storage.freeBytes = 300;
      await expectLater(
        () => controller.enqueueAttachments(
          channelId: 1,
          caption: 'no room',
          files: [
            ChatOutboxAttachmentInput(
              name: 'pic.jpg',
              mime: 'image/jpeg',
              bytes: Uint8List(100),
            ),
          ],
        ),
        throwsA(isA<ChatOutboxLowDiskException>()),
      );
      expect(controller.pendingCount, 0);

      // Too large (> 200 bytes) fails with ChatOutboxAttachmentTooLargeException.
      storage.freeBytes = 10000;
      await expectLater(
        () => controller.enqueueAttachments(
          channelId: 1,
          caption: 'too big',
          files: [
            ChatOutboxAttachmentInput(
              name: 'big.bin',
              mime: 'application/octet-stream',
              bytes: Uint8List(250),
            ),
          ],
        ),
        throwsA(isA<ChatOutboxAttachmentTooLargeException>()),
      );

      // Valid attachment queues cleanly offline.
      final entry = await controller.enqueueAttachments(
        channelId: 1,
        caption: 'sunset',
        files: [
          ChatOutboxAttachmentInput(
            name: 'sunset.jpg',
            mime: 'image/jpeg',
            bytes: Uint8List.fromList([10, 20, 30, 40]),
          ),
        ],
      );
      expect(controller.pendingCount, 1);
      expect(entry.hasAttachments, isTrue);

      // Edit caption while waiting preserves attachment descriptor & file.
      expect(
        await controller.editWaiting(
          clientMessageId: entry.clientMessageId,
          text: 'sunset over the bay',
        ),
        isTrue,
      );
      final waitingItem = controller.itemFor(controller.entries.single);
      expect(waitingItem.text, 'sunset over the bay');
      expect(waitingItem.attachments, hasLength(1));
      expect(waitingItem.attachments.single.name, 'sunset.jpg');
      expect(waitingItem.statusLabel, Errors.chatOutboxWaiting);
      expect(waitingItem.canEdit, isTrue);

      // Reconnect uploads attachment and posts message once.
      connectionMode.value = ConnectionMode.local;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.pendingCount, 0);
      expect(uploaded.keys.toList(), entry.attachmentIds);
      expect(uploaded.values.single, Uint8List.fromList([10, 20, 30, 40]));
      expect(postedAttachments, [entry.attachmentIds]);
      expect(controller.deliveryLabelFor(200), Errors.chatOutboxSent);
    },
  );

  test(
    'classifies slow-mode 429 vs global 429, 401, 404, 413, attachment 409/404, and unreachable',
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
      final attEntry = ChatOutboxEntry(
        clientMessageId: 'cid-3',
        channelId: 1,
        keyVersion: 1,
        ciphertext: Uint8List(48),
        writtenAt: DateTime.utc(2026, 12, 24),
        attachments: const [
          ChatOutboxAttachment(
            id: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            name: 'pic.jpg',
            mime: 'image/jpeg',
            size: 100,
            sealedSize: 116,
          ),
        ],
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

      final attTooLarge = ChatOutboxController.classifySendError(
        const ChatPostException(
          413,
          serverMessage: 'an attachment can be at most 4 GiB',
        ),
        attEntry,
      );
      expect(attTooLarge.kind, ChatOutboxErrorClass.permanent);
      expect(attTooLarge.failureKind, ChatOutboxFailureKind.attachmentTooLarge);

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

      final sweptAtt = ChatOutboxController.classifySendError(
        const ChatPostException(
          404,
          serverMessage: 'no attachment has that id',
        ),
        attEntry,
      );
      expect(sweptAtt.kind, ChatOutboxErrorClass.attachmentNotFoundOnServer);

      final existingAtt = ChatOutboxController.classifySendError(
        const ChatPostException(
          409,
          serverMessage: 'an attachment with that id already exists',
        ),
        attEntry,
      );
      expect(existingAtt.kind, ChatOutboxErrorClass.attachmentAlreadyExists);

      final conflict = ChatOutboxController.classifySendError(
        const ChatPostException(409),
        channelEntry,
      );
      expect(conflict.kind, ChatOutboxErrorClass.permanent);
      expect(conflict.failureKind, ChatOutboxFailureKind.conflict);
    },
  );

  test(
    'Errors provides plain-language copy for every outbox failure kind and exception',
    () {
      expect(Errors.chatOutboxWaiting, 'Waiting to send');
      expect(Errors.chatOutboxSent, 'Sent');
      expect(
        Errors.chatOutboxFailedTapToRetry,
        "Couldn't send. Tap to try again",
      );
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
        Errors.chatOutboxFailure(ChatOutboxFailureKind.attachmentMissing),
        Errors.chatOutboxAttachmentMissing,
      );
      expect(
        Errors.chatOutboxFailure(ChatOutboxFailureKind.attachmentTooLarge),
        Errors.chatOutboxAttachmentTooLarge,
      );
      expect(
        Errors.chatOutboxFailure(ChatOutboxFailureKind.lowDisk),
        Errors.chatOutboxLowDisk,
      );
      expect(
        Errors.chatOutboxFailure(ChatOutboxFailureKind.permanent),
        Errors.chatOutboxFailedTapToRetry,
      );
      expect(
        Errors.message(const ChatOutboxFullException(), 'send the message'),
        Errors.chatOutboxFull,
      );
      expect(
        Errors.message(
          const ChatOutboxAttachmentTooLargeException(),
          'send the file',
        ),
        Errors.chatOutboxAttachmentTooLarge,
      );
      expect(
        Errors.message(
          const ChatOutboxAttachmentTooLargeException(isWebLimit: true),
          'send the file',
        ),
        Errors.chatOutboxAttachmentTooLargeWeb,
      );
      expect(
        Errors.message(
          const ChatOutboxTooManyAttachmentsException(),
          'send the file',
        ),
        Errors.chatOutboxTooManyAttachments,
      );
      expect(
        Errors.message(const ChatOutboxLowDiskException(), 'send the file'),
        Errors.chatOutboxLowDisk,
      );
      expect(
        Errors.message(
          const ChatOutboxAttachmentMissingException('ab'),
          'send the file',
        ),
        Errors.chatOutboxAttachmentMissing,
      );
      expect(
        Errors.message(
          const ChatPostException(429, serverMessage: 'slow mode is on'),
          'send the message',
        ),
        'Slow mode is on.',
      );
    },
  );
}
