import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' hide pumpEventQueue;
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/controllers/chat_search_index_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';
import '../support/fake_search_index.dart';
import '../support/memory_outbox_storage.dart';

/// Ada's (7) sent message [id] in `general`, as her timeline holds it.
ChatTimelineMessage said(int id, String text) => ChatTimelineMessage(
  message: ChatMessage(
    id: id,
    channelId: 1,
    authorId: 7,
    keyVersion: 1,
    ciphertext: null,
    createdAt: DateTime.utc(2026, 12, 24).add(Duration(minutes: id)),
  ),
  state: ChatMessageState.ready,
  text: text,
);

/// State honesty for offline sending (#3481, scenario 5): a message waiting
/// in Ada's outbox is hers alone until it flushes. It is never shown as sent
/// or read, never searched as sent history, never reaches Bob, and never
/// touches the draft of another channel.
void main() {
  late ChatCrypto crypto;
  late ChatSearchIndexController index;
  late ValueNotifier<ConnectionMode?> connection;
  late ChatOutboxController outbox;
  late FakeChat chat;
  late ChatController c;
  late StreamController<FileEvent> bobEvents;
  late ChatUnreadController bobUnread;

  /// What the Quark stored, which is everything Bob can ever see.
  late List<ChatMessage> stored;

  setUpAll(() async => crypto = await ChatCrypto.load());

  setUp(() async {
    final account = FakeChatIdentity(crypto.generateIdentity());
    index = await openSearchIndex(crypto, account, MemoryChatSearchStorage());
    connection = ValueNotifier(ConnectionMode.offline);
    stored = [];
    bobEvents = StreamController.broadcast();
    var nextId = 600;
    outbox = ChatOutboxController(
      storage: MemoryOutboxStorage(),
      connectionMode: () => connection.value,
      connectionChanges: connection,
      keyChanges: ChangeNotifier(),
      sessionChanges: ValueNotifier<String?>('tok'),
      sessionToken: () => 'tok',
      reconnects: const Stream.empty(),
      ensureKeys: (_) async => false,
      currentVersion: (_) => 1,
      now: () => DateTime.utc(2026, 12, 24, 15),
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
            final message = ChatMessage(
              id: nextId++,
              channelId: channelId,
              authorId: 7,
              keyVersion: keyVersion,
              ciphertext: ciphertext,
              createdAt: DateTime.utc(2026, 12, 24, 15),
              rootId: rootId,
            );
            stored.add(message);
            // The Quark tells every member about the message it stored.
            bobEvents.add(
              FileEvent(
                kind: 'chat_message_created',
                path: '',
                data: {
                  'channelId': channelId,
                  'message': {'id': message.id, 'authorId': 7},
                },
              ),
            );
            return message;
          },
      observeLifecycle: false,
    )..start();
    bobUnread = ChatUnreadController(
      listChannels: () async => const [
        ChatChannel(id: 1, name: 'general', isDefault: true),
      ],
      markRead: (channelId, messageId) async => ChatReadMarker(
        channelId: channelId,
        lastReadMessageId: messageId,
        unreadCount: 0,
      ),
      currentUserId: () => 8,
      events: bobEvents.stream,
    );
    await bobUnread.refresh();
    chat = FakeChat(searchIndex: index, outbox: outbox)
      ..entries[1] = [said(501, 'Lunch at noon?')];
    c = chat.controller..select('general');
    await c.refresh();
    chat.opened[1]!.setEntries(chat.entries[1]!);
    await pumpEventQueue();
  });

  tearDown(() async {
    c.dispose();
    outbox.dispose();
    bobUnread.dispose();
    index.dispose();
    connection.dispose();
    await bobEvents.close();
    ChatController.clearSessionDrafts();
  });

  Future<void> reconnect() async {
    connection.value = ConnectionMode.local;
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
    }
  }

  test('a queued message is waiting, not sent or read, and Bob sees nothing '
      'until it flushes', () async {
    await c.send('on my way');

    final waiting = c.outboundItems.single;
    expect(waiting.text, 'on my way');
    expect(waiting.state, ChatOutboxItemState.queued);
    expect(waiting.statusLabel, Errors.chatOutboxWaiting);
    expect(c.messageItems.map((i) => i.id), isNot(contains(waiting.id)));
    expect(c.messageItems.map((i) => i.deliveryLabel), everyElement(isNull));
    expect(chat.marked, isEmpty, reason: 'nothing to mark read yet');
    expect(stored, isEmpty);
    expect(bobUnread.countOf(1), 0);

    await reconnect();

    expect(c.outboundItems, isEmpty);
    expect(stored.map((m) => utf8.decode(m.ciphertext!)), ['on my way']);
    expect(outbox.deliveryLabelFor(stored.single.id), Errors.chatOutboxSent);
    expect(bobUnread.countOf(1), 1);
  });

  // #5985: "Sent" under every message says nothing the newest one doesn't.
  test('only the newest of her sent messages says Sent', () async {
    await c.send('on my way');
    await c.send('with cake');
    await reconnect();
    final [first, second] = [for (final m in stored) m.id];

    chat.opened[1]!.setEntries([
      said(501, 'Lunch at noon?'),
      said(first, 'on my way'),
      said(second, 'with cake'),
    ]);
    expect(outbox.deliveryLabelFor(first), Errors.chatOutboxSent);
    expect(
      {for (final i in c.messageItems) i.id: ?i.deliveryLabel},
      {'$second': Errors.chatOutboxSent},
    );
  });

  test('a queued message is not found by search as sent history', () async {
    await c.send('lunch moved to one');
    c
      ..toggleSearch()
      ..search('lunch');

    expect(c.searchResults?.map((r) => r.id), [501]);
    expect(index.search(1, 'moved'), isEmpty);
  });

  test("queuing in one channel leaves another channel's draft alone", () async {
    c.setDraft(2, 'half a thought');
    c.setDraft(1, 'see you there');

    await c.send('see you there');

    expect(c.draftFor(1), isEmpty);
    expect(c.draftFor(2), 'half a thought');

    await reconnect();

    expect(stored, hasLength(1));
    expect(c.draftFor(2), 'half a thought');
  });
}
