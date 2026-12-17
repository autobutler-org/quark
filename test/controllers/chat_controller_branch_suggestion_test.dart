import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';

/// Client-side side-conversation suggestions for repeated quote-replies
/// (#4435) on [ChatController].
void main() {
  tearDown(ChatController.clearSessionDrafts);

  ChatTimelineMessage msg(
    int id, {
    int author = 7,
    String text = 'hello',
    int? replyTo,
    ChatBranch? branch,
    ChatStickerItem? sticker,
    List<ChatOpenAttachment> attachments = const [],
  }) => ChatTimelineMessage(
    message: ChatMessage(
      id: id,
      channelId: 1,
      authorId: author,
      keyVersion: 1,
      ciphertext: null,
      createdAt: DateTime.utc(2026, 12, 1, 10, id),
      branch: branch,
    ),
    state: ChatMessageState.ready,
    text: text,
    replyTo: replyTo,
    sticker: sticker,
    attachments: attachments,
  );

  Future<FakeChat> openGeneral({
    List<ChatChannel>? channels,
    bool unlocked = true,
    bool waiting = false,
  }) async {
    final chat = FakeChat(
      channels: channels,
      members: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        ChatMember(userId: 8, name: 'bob', permissions: memberSet),
      ],
      unlocked: unlocked,
    );
    if (waiting) chat.waiting.add(1);
    chat.controller.select('general');
    await chat.controller.refresh();
    return chat;
  }

  test(
    'suggests moving repeated quote-replies into a side conversation',
    () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.fakeEntries = [
        msg(10, author: 7, text: 'The sink is leaking'),
        msg(11, author: 8, text: 'Did you shut the valve?', replyTo: 10),
        msg(12, author: 7, text: 'Yes, under the cabinet', replyTo: 11),
        msg(13, author: 8, text: 'Calling the plumber now', replyTo: 12),
      ];

      final suggestion = c.branchSuggestion;
      expect(suggestion, isNotNull);
      expect(suggestion!.rootMessageId, '10');
      expect(suggestion.rootAuthorName, 'ada');
      expect(suggestion.replyCount, 3);
      expect(suggestion.rootPreview, 'The sink is leaking');
      expect(suggestion.isFromActiveReply, isFalse);

      c.dismissBranchSuggestion('10');
      expect(c.branchSuggestion, isNull);
      c.dispose();
    },
  );

  test(
    'accepting an active-reply suggestion transfers the draft to the branch',
    () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.fakeEntries = [
        msg(10, author: 7, text: 'The sink is leaking'),
        msg(11, author: 8, text: 'Did you shut the valve?', replyTo: 10),
        msg(12, author: 7, text: 'Yes, under the cabinet', replyTo: 11),
      ];

      expect(c.branchSuggestion, isNull);
      c.startReply('12');
      c.setDraft(1, 'I can call the plumber tomorrow');

      final suggestion = c.branchSuggestion;
      expect(suggestion, isNotNull);
      expect(suggestion!.rootMessageId, '10');
      expect(suggestion.replyCount, 2);
      expect(suggestion.isFromActiveReply, isTrue);

      final accepted = c.acceptBranchSuggestion();
      expect(accepted, '10');
      expect(c.replyingTo, isNull);
      expect(c.draftFor(1), isEmpty);

      // Opening that branch receives the transferred draft, and hides the card.
      c.select('1', branchId: '10');
      expect(c.branchDraft, 'I can call the plumber tomorrow');
      expect(c.branchSuggestion, isNull);

      // Sending clears the transferred draft.
      await c.sendInBranch('I can call the plumber tomorrow');
      expect(c.branchDraft, isEmpty);
      c.dispose();
    },
  );

  test(
    'accepting a passive suggestion leaves an unrelated channel draft intact',
    () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.fakeEntries = [
        msg(10, author: 7, text: 'The sink is leaking'),
        msg(11, author: 8, text: 'Reply 1', replyTo: 10),
        msg(12, author: 7, text: 'Reply 2', replyTo: 10),
        msg(13, author: 8, text: 'Reply 3', replyTo: 10),
      ];
      c.setDraft(1, 'Unrelated note');

      expect(c.acceptBranchSuggestion(), '10');
      expect(c.draftFor(1), 'Unrelated note');
      c.select('1', branchId: '10');
      expect(c.branchDraft, isEmpty);
      c.dispose();
    },
  );

  test('closing the branch drops an unsent transferred draft', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    chat.opened[1]!.fakeEntries = [
      msg(10, author: 7, text: 'The sink is leaking'),
      msg(11, author: 8, text: 'Reply 1', replyTo: 10),
      msg(12, author: 7, text: 'Reply 2', replyTo: 11),
    ];
    c.startReply('12');
    c.setDraft(1, 'Draft reply');
    expect(c.acceptBranchSuggestion(), '10');
    c.select('1', branchId: '10');
    expect(c.branchDraft, 'Draft reply');

    c.select('1');
    expect(c.branchDraft, isEmpty);
    c.dispose();
  });

  test(
    'hidden without send permission, while locked, waiting, searching, or editing',
    () async {
      final readOnlyChat = await openGeneral(
        channels: const [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: {ChatPermission.readMessages},
          ),
        ],
      );
      readOnlyChat.opened[1]!.fakeEntries = [
        msg(10, text: 'Root'),
        msg(11, replyTo: 10),
        msg(12, replyTo: 10),
        msg(13, replyTo: 10),
      ];
      expect(readOnlyChat.controller.branchSuggestion, isNull);
      readOnlyChat.controller.dispose();

      final waitingChat = await openGeneral(waiting: true);
      waitingChat.opened[1]!.fakeEntries = [
        msg(10, text: 'Root'),
        msg(11, replyTo: 10),
        msg(12, replyTo: 10),
        msg(13, replyTo: 10),
      ];
      expect(waitingChat.controller.branchSuggestion, isNull);
      waitingChat.controller.dispose();

      final chat = await openGeneral();
      chat.opened[1]!.fakeEntries = [
        msg(10, author: 7, text: 'Root'),
        msg(11, author: 8, replyTo: 10),
        msg(12, author: 7, replyTo: 10),
        msg(13, author: 8, replyTo: 10),
      ];
      expect(chat.controller.branchSuggestion, isNotNull);

      chat.controller.toggleSearch();
      expect(chat.controller.branchSuggestion, isNull);
      chat.controller.toggleSearch();
      expect(chat.controller.branchSuggestion, isNotNull);

      chat.controller.startEdit('10');
      expect(chat.controller.branchSuggestion, isNull);
      chat.controller.cancelEdit();
      expect(chat.controller.branchSuggestion, isNotNull);
      chat.controller.dispose();
    },
  );

  test(
    'uses sticker name or file name as preview when root has no text',
    () async {
      final chat = await openGeneral();
      final c = chat.controller;
      final sticker = ChatStickers.find('quark', 'waving-cat')!;
      chat.opened[1]!.fakeEntries = [
        msg(10, text: '[Sticker: waving cat]', sticker: sticker),
        msg(11, replyTo: 10),
        msg(12, replyTo: 10),
        msg(13, replyTo: 10),
      ];
      expect(c.branchSuggestion?.rootPreview, 'Sticker: waving cat');

      chat.opened[1]!.fakeEntries = [
        msg(
          20,
          text: '',
          attachments: [
            ChatOpenAttachment(
              id: 'a' * 64,
              name: 'plumber-quote.pdf',
              mime: 'application/pdf',
              size: 100,
              key: Uint8List(32),
              nonce: Uint8List(16),
            ),
          ],
        ),
        msg(21, replyTo: 20),
        msg(22, replyTo: 20),
        msg(23, replyTo: 20),
      ];
      expect(c.branchSuggestion?.rootPreview, 'plumber-quote.pdf');
      c.dispose();
    },
  );
}
