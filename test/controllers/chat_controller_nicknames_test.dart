import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/events_service.dart';

import '../support/fake_chat.dart';
import '../support/fake_chat_nicknames.dart';

ChatTimelineMessage said(int id, int author, String text, {int? replyTo}) =>
    ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: 1,
        authorId: author,
        keyVersion: 1,
        ciphertext: utf8.encode(text),
        createdAt: DateTime.utc(2026, 9, 25, 10, id),
      ),
      state: ChatMessageState.ready,
      text: text,
      replyTo: replyTo,
    );

ChatTimelineSystem removed(int userId, String name) => ChatTimelineSystem(
  event: ChatChannelEvent(
    id: 3,
    channelId: 1,
    kind: ChatChannelEvent.memberRemoved,
    actorId: 7,
    payload: jsonEncode({'userId': userId, 'name': name}),
    createdAt: DateTime.utc(2026, 9, 25),
  ),
  isVerified: true,
);

/// The nicknames people chose (#5386), everywhere the chat page names someone,
/// and nowhere in an anonymous channel.
void main() {
  Map<int, String> nicknames() => {7: 'Annie', 8: 'Bobby Lee'};

  final members = [
    ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
    ChatMember(
      groupId: 1,
      name: 'everyone',
      permissions: memberSet,
      users: const [
        ChatMemberUser(id: 8, username: 'bob'),
        ChatMemberUser(id: 9, username: 'cy'),
      ],
    ),
  ];

  const dm = ChatChannel(
    id: 5,
    name: '',
    kind: ChatChannel.directKind,
    permissions: memberSet,
    members: [
      ChatMemberUser(id: 7, username: 'ada'),
      ChatMemberUser(id: 8, username: 'bob'),
    ],
  );

  Future<FakeChat> open({
    List<ChatChannel>? channels,
    List<ChatMember>? inIt,
    bool isAdmin = false,
  }) async {
    final chat = FakeChat(
      channels: channels ?? [...fakeChannels, dm],
      members: inIt ?? members,
      isAdmin: isAdmin,
      nicknames: FakeChatNicknames(nicknames()),
    );
    addTearDown(chat.controller.dispose);
    addTearDown(chat.nicknames.dispose);
    chat.controller.select('1');
    await chat.controller.refresh();
    await chat.controller.refreshNicknames();
    return chat;
  }

  test('names authors, quotes, system lines and who is typing', () async {
    final chat = await open();
    chat.opened[1]!
      ..fakeEntries = [
        said(4, 8, 'hi @ada'),
        said(5, 7, 'yes', replyTo: 4),
        removed(8, 'bob'),
        removed(9, 'cy'),
      ]
      ..fakeTyping = {8};
    final items = chat.controller.messageItems.reversed.toList();

    expect(items[0].authorName, 'Bobby Lee');
    expect(items[1].quote!.authorName, 'Bobby Lee');
    expect(items[1].quote!.text, 'hi @Annie');
    expect(items[2].body, 'Annie removed Bobby Lee');
    expect(items[3].body, 'Annie removed cy');
    expect(chat.controller.typingNames, ['Bobby Lee']);

    chat.controller.startReply('4');
    expect(chat.controller.replyingTo!.authorName, 'Bobby Lee');
    expect(chat.controller.replyingTo!.text, 'hi @Annie');
  });

  test('a message keeps the username, which the widgets label', () async {
    final chat = await open();
    chat.opened[1]!.fakeEntries = [said(4, 8, 'hi @ada')];

    expect(chat.controller.messageItems.single.body, 'hi @ada');
    expect(chat.controller.mentionNames, ['ada', 'bob', 'cy']);
    expect(chat.controller.currentUserName, 'ada');
    expect(chat.controller.mentionLabels, {'ada': 'Annie', 'bob': 'Bobby Lee'});

    await chat.controller.send('to @bob');
    expect(chat.opened[1]!.sent, ['to @bob']);
  });

  test('names direct messages, whoever a chat starts with, and where a '
      'message is forwarded', () async {
    final chat = await open();
    chat.opened[1]!.fakeEntries = [said(4, 8, 'hi')];
    final direct = chat.controller.directMessageItems.single;
    expect(direct.name, 'Bobby Lee');
    expect(chat.controller.channelNameOf(5), 'Bobby Lee');
    expect(
      chat.controller.forwardDestinations('4').map((c) => c.name),
      contains('Bobby Lee'),
    );
    await chat.controller.loadPeople();
    expect(chat.controller.people.map((p) => p.name), [
      'Bobby Lee (bob)',
      'cy',
    ]);
  });

  test('the member list keeps the username beside the nickname', () async {
    final chat = await open();
    final [ada, everyone] = chat.controller.memberItems;
    expect((ada.name, ada.accountName), ('Annie', 'ada'));
    expect((everyone.name, everyone.accountName), ('everyone', null));
    final [bob, cy] = everyone.members;
    expect((bob.name, bob.accountName), ('Bobby Lee', 'bob'));
    expect((cy.name, cy.accountName), ('cy', null));
  });

  test('previews and other lines draw the mention', () async {
    final chat = FakeChat(
      channels: [
        const ChatChannel(
          id: 1,
          name: 'general',
          permissions: memberSet,
          lastMessageId: 4,
        ),
        const ChatChannel(
          id: 6,
          name: 'masks',
          permissions: memberSet,
          lastMessageId: 9,
          anonymous: true,
          selfId: -70,
        ),
      ],
      nicknames: FakeChatNicknames(nicknames()),
    );
    addTearDown(chat.controller.dispose);
    addTearDown(chat.nicknames.dispose);
    chat.unreadMessages[1] = [said(4, 8, 'hi @ada').message];
    chat.unreadMessages[6] = [
      ChatMessage(
        id: 9,
        channelId: 6,
        authorId: -80,
        keyVersion: 1,
        ciphertext: utf8.encode('hi @ada'),
        createdAt: DateTime.utc(2026, 9, 25),
      ),
    ];
    chat.controller.select('1');
    await chat.controller.refresh();
    await chat.controller.refreshNicknames();
    await pumpEventQueue();

    expect(chat.controller.channelItems.map((c) => c.preview), [
      'hi @Annie',
      'hi @ada',
    ]);
    expect(chat.controller.nicknamed('hi @ada'), 'hi @Annie');
    expect(chat.controller.nicknamedIn(1, 'hi @ada'), 'hi @Annie');
    // The saved list spans channels, and one not listed might be anonymous.
    expect(chat.controller.nicknamedIn(6, 'hi @ada'), 'hi @ada');
    expect(chat.controller.nicknamedIn(404, 'hi @ada'), 'hi @ada');
  });

  test('a search for a mention finds it by nickname', () async {
    final chat = await open();
    chat.opened[1]!.fakeEntries = [said(4, 8, 'hi @ada'), said(5, 8, 'no')];
    chat.controller
      ..toggleSearch()
      ..search('@annie');
    expect(chat.controller.messageItems.single.id, '4');
  });

  test('identity warnings name the account', () async {
    final chat = await open();
    chat.channelKeyMismatches[1] = {8};
    expect(chat.controller.keyMismatches, [(userId: 8, name: 'bob')]);
    expect(chat.controller.accountNameOf(8), 'bob');
  });

  test('a change shows without a reload', () async {
    final chat = await open();
    chat.nicknames.nicknames = {8: 'Rob'};
    var told = 0;
    chat.controller.addListener(() => told++);
    chat.nicknames.events.add(
      const FileEvent(kind: 'chat_nicknames_changed', path: ''),
    );
    await pumpEventQueue();
    expect(chat.controller.nameOf(8), 'Rob');
    expect(chat.controller.nameOf(7), 'ada');
    expect(told, greaterThan(0));
  });

  test('only an admin is offered to clear one', () async {
    expect((await open()).controller.canClearNicknames, isFalse);
    final chat = await open(isAdmin: true);
    expect(chat.controller.canClearNicknames, isTrue);
    expect(await chat.controller.clearNickname('8'), isNull);
    expect(chat.controller.nameOf(8), 'bob');
    chat.nicknames.error = Exception('no');
    expect(await chat.controller.clearNickname('7'), isException);
  });

  // The two views of an anonymous channel (#2949): an admin, who sees the
  // account behind each alias, and a member, who sees pseudonyms. Alias "ada"
  // is spelled like account 7's username and belongs to account 8.
  for (final (label, isAdmin, rows) in [
    (
      'an admin',
      true,
      const [
        ChatMember(
          userId: 7,
          name: 'ada',
          permissions: memberSet,
          pseudonymId: -70,
          alias: 'Fox',
        ),
        ChatMember(
          userId: 8,
          name: 'bob',
          permissions: memberSet,
          pseudonymId: -80,
          alias: 'ada',
        ),
      ],
    ),
    (
      'a member',
      false,
      const [
        ChatMember(
          userId: -70,
          name: 'Fox',
          permissions: memberSet,
          pseudonymId: -70,
          alias: 'Fox',
        ),
        ChatMember(
          userId: -80,
          name: 'ada',
          permissions: memberSet,
          pseudonymId: -80,
          alias: 'ada',
        ),
      ],
    ),
  ]) {
    test('an anonymous channel shows no nickname to $label', () async {
      final chat = await open(
        channels: const [
          ChatChannel(
            id: 1,
            name: 'masks',
            permissions: memberSet,
            anonymous: true,
            selfId: -70,
          ),
        ],
        inIt: rows,
        isAdmin: isAdmin,
      );
      final c = chat.controller;
      chat.opened[1]!
        ..fakeEntries = [
          said(4, -80, 'hi @ada and @Fox'),
          said(5, -70, 'yes', replyTo: 4),
          removed(-80, 'ada'),
        ]
        ..fakeTyping = {-80};
      c.startReply('4');

      final shown = [
        for (final m in c.messageItems) ...[
          m.authorName,
          m.body,
          m.quote?.authorName,
          m.quote?.text,
        ],
        for (final m in c.memberItems) ...[m.name, m.accountName],
        ...c.typingNames,
        c.replyingTo!.authorName,
        c.replyingTo!.text,
        c.nicknamed('@ada @bob'),
        ...c.mentionLabels.values,
      ];
      expect(shown.whereType<String>().join('\n'), isNot(contains('Annie')));
      expect(shown.whereType<String>().join('\n'), isNot(contains('Bobby')));
      expect(shown, contains('hi @ada and @Fox'));
      expect(c.canClearNicknames, isFalse);
      expect(c.canEditNickname, isFalse);
    });
  }

  test('labels come with the members and their messages', () async {
    final chat = await open(
      inIt: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        const ChatMember(
          groupId: 1,
          name: 'everyone',
          permissions: memberSet,
          users: [ChatMemberUser(id: 8, username: 'bob', label: 'Cook')],
        ),
      ],
    );
    chat.opened[1]!.fakeEntries = [said(4, 8, 'hi'), said(5, 7, 'yes')];
    final c = chat.controller;

    expect(c.messageItems.map((m) => m.authorLabel), [null, 'Cook']);
    expect(c.memberItems.last.members.single.label, 'Cook');
    expect(c.myLabel, isNull);
    expect(c.canEditLabel, isTrue);
    expect(c.canEditNickname, isTrue);
    expect(c.canClearLabels, isFalse);

    final loads = chat.memberLoads;
    expect(await c.setLabel('Host'), isTrue);
    expect(chat.calls.last, 'label 1 "Host"');
    expect(chat.memberLoads, loads + 1);

    chat.failWith = Exception('no');
    expect(await c.setLabel('Host'), isFalse);
    expect(c.saveError, isException);
  });

  test('an admin clears a label, and nobody labels an anonymous '
      'channel', () async {
    final chat = await open(isAdmin: true);
    expect(chat.controller.canClearLabels, isTrue);
    expect(await chat.controller.clearLabel('8'), isNull);
    expect(chat.calls.last, 'clear label 1 user=8');
    chat.failWith = Exception('no');
    expect(await chat.controller.clearLabel('8'), isException);

    final masks = await open(
      isAdmin: true,
      channels: const [
        ChatChannel(
          id: 1,
          name: 'masks',
          permissions: memberSet,
          anonymous: true,
          selfId: -70,
        ),
      ],
    );
    expect(masks.controller.canEditLabel, isFalse);
    expect(masks.controller.canClearLabels, isFalse);
  });
}
