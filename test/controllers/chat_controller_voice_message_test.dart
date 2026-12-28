import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/controllers/chat_voice_recorder_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';
import '../support/memory_outbox_storage.dart';

/// A browser tab's queue, which holds small files only.
class _WebOutboxStorage extends MemoryOutboxStorage {
  @override
  bool get isWeb => true;
}

/// A recorded voice message (#5837) waits in its channel's composer until it
/// is sent, and goes through the outbox like any file.
void main() {
  tearDown(ChatController.clearSessionDrafts);

  const voice = ChatVoiceItem(duration: Duration(seconds: 3), levels: [1]);

  RecordedVoiceMessage recording([int size = 3]) => (
    name: 'Voice message.m4a',
    mime: 'audio/mp4',
    bytes: Uint8List(size),
    voice: voice,
  );

  Future<void> open(FakeChat chat) async {
    chat.controller.select('general');
    await chat.controller.refresh();
  }

  test('waits in its own channel, even once chat has been left', () async {
    final chat = FakeChat();
    await open(chat);
    final stage = chat.controller.stageRecordingFor(1);
    chat.controller
      ..select('2')
      ..dispose();
    stage(recording());

    final later = FakeChat();
    await open(later);
    final c = later.controller;
    expect(c.stagedAttachmentItem(2), isNull);
    final item = c.stagedAttachmentItem(1)!;
    expect((item.kind, item.voice), (ChatAttachmentKind.voice, voice));

    expect(await c.sendStagedAttachment(''), isNull);
    expect(later.opened[1]!.sentVoices, [voice]);
    expect(c.stagedAttachmentItem(1), isNull);
    c.dispose();
  });

  test('is removed like a file, and forgotten with the drafts', () async {
    final chat = FakeChat();
    await open(chat);
    final c = chat.controller..stageRecordingFor(1)(recording());
    c.clearStagedAttachment(1);
    expect(c.stagedAttachmentItem(1), isNull);

    c.stageRecordingFor(1)(recording());
    ChatController.clearSessionDrafts();
    expect(c.stagedAttachmentItem(1), isNull);
    c.dispose();
  });

  test('is never offered to the next account on the device', () async {
    final chat = FakeChat();
    await open(chat);
    chat.controller.stageRecordingFor(1)(recording());

    final other = ChatController(
      currentUserId: () => 8,
      messagesFor: FakeChatMessages.new,
    );
    expect(other.stagedAttachmentItem(1), isNull);
    expect(chat.controller.stagedAttachmentItem(1), isNotNull);
    other.dispose();
    chat.controller.dispose();
  });

  test('is sent to its own channel after another is opened', () async {
    final chat = FakeChat();
    await open(chat);
    final c = chat.controller..stageRecordingFor(1)(recording());
    c.select('2');
    await c.refresh();

    expect(await c.sendStagedAttachment('', channelId: 1), isNull);
    expect(chat.opened[1]!.sentVoices, [voice]);
    expect(chat.opened[2]!.sentVoices, isEmpty);
    expect(c.stagedAttachmentItem(1), isNull);
    c.dispose();
  });

  group('through the outbox', () {
    late ValueNotifier<ConnectionMode?> connection;
    late List<Uint8List> posted;
    late ChangeNotifier changes;

    setUp(() {
      connection = ValueNotifier(ConnectionMode.offline);
      changes = ChangeNotifier();
      posted = [];
      addTearDown(connection.dispose);
      addTearDown(changes.dispose);
    });

    Future<FakeChat> openWith(MemoryOutboxStorage storage) async {
      final outbox = ChatOutboxController(
        storage: storage,
        connectionMode: () => connection.value,
        connectionChanges: connection,
        keyChanges: changes,
        sessionChanges: changes,
        sessionToken: () => 'tok',
        reconnects: const Stream.empty(),
        ensureKeys: (_) async => false,
        currentVersion: (_) => 1,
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
        sealAttachment: (input) async => ChatOutboxSealedAttachment(
          descriptor: AttachmentDescriptor(
            id: 'a' * 64,
            key: Uint8List(32),
            nonce: Uint8List(16),
            name: input.name,
            mime: input.mime,
            size: input.bytes.length,
            voice: input.voice,
          ),
          sealedSize: input.bytes.length,
          openSealedStream: () => Stream.value(input.bytes),
        ),
        putAttachment: (channelId, id, body) async => 3,
        postMessage:
            (
              channelId,
              keyVersion,
              ciphertext, {
              clientMessageId,
              attachmentIds,
              rootId,
            }) async {
              posted.add(ciphertext);
              return ChatMessage(
                id: 600,
                channelId: channelId,
                authorId: 7,
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                createdAt: DateTime.utc(2026, 12, 28),
              );
            },
        observeLifecycle: false,
      )..start();
      final chat = FakeChat(
        outbox: outbox,
        connectionMode: () => connection.value,
        connectionChanges: connection,
      );
      addTearDown(() {
        chat.controller.dispose();
        outbox.dispose();
      });
      await open(chat);
      return chat;
    }

    test('one sent offline waits, and goes once when back', () async {
      final chat = await openWith(MemoryOutboxStorage());
      final c = chat.controller..stageRecordingFor(1)(recording());

      expect(await c.sendStagedAttachment(''), isNull);
      expect(c.stagedAttachmentItem(1), isNull);
      final waiting = c.outboundItems.single;
      expect(waiting.attachments.single.name, 'Voice message');
      expect(posted, isEmpty);

      connection.value = ConnectionMode.local;
      for (var i = 0; i < 5; i++) {
        await pumpEventQueue();
      }
      expect(c.outboundItems, isEmpty);
      final message = decodeAttachmentMessage(posted.single)!;
      expect(message.attachments.single.voice, voice);
    });

    const tooLong = ChatConfig.outboxAttachmentMaxBytesWeb + 1;

    test('one too long for a browser queue stays in the composer while '
        'offline', () async {
      final chat = await openWith(_WebOutboxStorage());
      final c = chat.controller..stageRecordingFor(1)(recording(tooLong));

      expect(
        await c.sendStagedAttachment(''),
        isA<ChatOutboxAttachmentTooLargeException>(),
      );
      expect(c.stagedAttachmentItem(1)!.voice, voice);
      expect(chat.opened[1]!.sentVoices, isEmpty);

      connection.value = ConnectionMode.local;
      await pumpEventQueue();
      expect(await c.sendStagedAttachment(''), isNull);
      expect(chat.opened[1]!.sentVoices, [voice]);
      expect(c.stagedAttachmentItem(1), isNull);
    });
  });
}
