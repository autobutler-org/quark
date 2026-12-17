import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';

/// Stickers (#4410): sent as a reference with a fallback caption, drawn as
/// the picture, quoted by name, and found by search.
void main() {
  tearDown(ChatController.clearSessionDrafts);

  final cat = ChatStickers.find('quark', 'waving-cat')!;

  ChatMessage message(int id, {int author = 7}) => ChatMessage(
    id: id,
    channelId: 1,
    authorId: author,
    keyVersion: 1,
    ciphertext: null,
    createdAt: DateTime.utc(2026, 9, 25, 10, id),
  );

  Future<FakeChat> openGeneral() async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    return chat;
  }

  test('sends the sticker with its caption, and the draft stays', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    c.setDraft(1, 'half written');

    await c.sendSticker(cat);

    final general = chat.opened[1]!;
    expect(general.sent, ['[Sticker: waving cat]']);
    expect(general.sentStickers, [cat]);
    expect(general.sentReplyTo, [null]);
    expect(general.sentPreviews, [null]);
    expect(c.draftFor(1), 'half written');
    c.dispose();
  });

  test('a reply begun before quotes its message and ends there', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    chat.opened[1]!.fakeEntries = [
      ChatTimelineMessage(
        message: message(5),
        state: ChatMessageState.ready,
        text: 'good morning!',
      ),
    ];
    c.startReply('5');

    await c.sendSticker(cat);

    expect(chat.opened[1]!.sentReplyTo, [5]);
    expect(c.replyingTo, isNull);
    c.dispose();
  });

  test(
    'a failed sticker waits for retry and never lands in the draft',
    () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.onSend = (_) async => throw Exception('offline');

      await c.sendSticker(cat);
      expect(c.outboundSends.single.failed, isTrue);
      expect(c.outboundSends.single.sticker, cat);

      c.dispose();
      expect(c.draftFor(1), isEmpty);
    },
  );

  test(
    'a sticker message is drawn as its sticker and quoted by name',
    () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.fakeEntries = [
        ChatTimelineMessage(
          message: message(5),
          state: ChatMessageState.ready,
          text: '[Sticker: waving cat]',
          sticker: cat,
        ),
        ChatTimelineMessage(
          message: message(6, author: 8),
          state: ChatMessageState.ready,
          text: 'so cute',
          replyTo: 5,
        ),
      ];

      final items = {for (final item in c.messageItems) item.id: item};
      expect(items['5']!.sticker, cat);
      expect(items['6']!.sticker, isNull);
      expect(items['6']!.quote?.sticker, cat);
      expect(items['6']!.quote?.text, 'waving cat');

      c.startReply('5');
      expect(c.replyingTo?.text, 'Sticker: waving cat');
      expect(c.replyingTo?.sticker, cat);
      c.dispose();
    },
  );

  test('a sticker that did not open shows nothing of it', () async {
    final chat = await openGeneral();
    chat.opened[1]!.fakeEntries = [
      ChatTimelineMessage(
        message: message(5),
        state: ChatMessageState.waiting,
        sticker: cat,
      ),
    ];

    expect(chat.controller.messageItems.single.sticker, isNull);
    chat.controller.dispose();
  });

  test('search finds a sticker by its name', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    chat.opened[1]!.fakeEntries = [
      ChatTimelineMessage(
        message: message(5),
        state: ChatMessageState.ready,
        text: '[Sticker: waving cat]',
        sticker: cat,
      ),
      ChatTimelineMessage(
        message: message(6),
        state: ChatMessageState.ready,
        text: 'the dog is asleep',
      ),
    ];

    c
      ..toggleSearch()
      ..search('Waving');
    expect(c.messageItems.map((i) => i.id), ['5']);
    c.search('sticker');
    expect(c.messageItems.map((i) => i.id), ['5']);
    c.dispose();
  });
}
