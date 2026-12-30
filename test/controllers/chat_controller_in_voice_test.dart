import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_channel_previews_controller.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/chat_message.dart';

import '../support/fake_chat.dart';

/// "Ada is in voice" (#5944): a line of its own that everything else in chat
/// takes as text.
void main() {
  tearDown(ChatController.clearSessionDrafts);

  ChatTimelineMessage entry(
    int id, {
    String? text = 'bob is in voice',
    ChatMessageState state = ChatMessageState.ready,
    int author = 8,
    bool inVoice = true,
    int? replyTo,
  }) => ChatTimelineMessage(
    message: ChatMessage(
      id: id,
      channelId: 1,
      authorId: author,
      keyVersion: 1,
      ciphertext: null,
      createdAt: DateTime.utc(2026, 12, 29, 10, id),
    ),
    state: state,
    text: text,
    inVoice: inVoice,
    replyTo: replyTo,
  );

  Future<FakeChat> open(List<ChatTimelineEntry> entries) async {
    final chat = FakeChat();
    addTearDown(chat.controller.dispose);
    chat.controller.select('general');
    await chat.controller.refresh();
    chat.opened[1]!.fakeEntries = entries;
    return chat;
  }

  test('names its author, whatever its text says', () async {
    final c = (await open([
      entry(5, text: 'someone else is in voice'),
    ])).controller;
    final item = c.messageItems.single;
    expect(item.isInVoice, isTrue);
    expect(item.body, '${item.authorName} is in voice');
  });

  test('one that did not open is no such line', () async {
    final c = (await open([
      entry(5, text: null, state: ChatMessageState.waiting),
    ])).controller;
    expect(c.messageItems.single.isInVoice, isFalse);
  });

  test('replies and search take it as text', () async {
    final c = (await open([
      entry(5),
      entry(6, text: 'on my way', inVoice: false, replyTo: 5),
    ])).controller;
    final items = {for (final item in c.messageItems) item.id: item};
    expect(items['6']!.quote?.text, 'bob is in voice');

    c.startReply('5');
    expect(c.replyingTo?.text, items['5']!.body);

    c
      ..toggleSearch()
      ..search('in voice');
    expect(c.messageItems.map((i) => i.id), ['5']);
  });

  test('is forwarded as its text', () async {
    final chat = await open([entry(5)]);
    expect(await chat.controller.forward('5', '1'), isNull);
    expect(chat.opened[1]!.forwarded, ['bob is in voice']);
  });

  test('the channel list previews it as text', () {
    final plain = utf8.encode(
      '{"v":1,"text":"bob is in voice","attachments":[],"room":{}}',
    );
    expect(
      ChatChannelPreviewsController.lineOf(plain, entry(5).message),
      'bob is in voice',
    );
  });

  test('its author cannot edit it', () async {
    final chat = await open([]);
    final me = int.parse(chat.controller.currentUserKey!);
    chat.opened[1]!.fakeEntries = [
      entry(5, author: me),
      entry(6, author: me, text: 'hi', inVoice: false),
    ];
    chat.controller.startEdit('5');
    expect(chat.controller.editingMessageId, isNull);
    chat.controller.startEdit('6');
    expect(chat.controller.editingMessageId, '6');
  });
}
