import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_poll_export.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';

ChatChannelEvent event(
  String kind,
  Map<String, Object> payload, {
  int actor = 7,
}) => ChatChannelEvent(
  id: 3,
  channelId: 1,
  kind: kind,
  actorId: actor,
  payload: jsonEncode(payload),
  createdAt: DateTime.utc(2026, 9, 25),
);

ChatMessage message(int id, {int author = 7}) => ChatMessage(
  id: id,
  channelId: 1,
  authorId: author,
  keyVersion: 1,
  ciphertext: null,
  createdAt: DateTime.utc(2026, 9, 25, 10, id),
);

void main() {
  // A failed send left at dispose becomes a session draft; keep each case
  // from leaking one into the next.
  tearDown(ChatController.clearSessionDrafts);

  test('opens general for the general slug, and before any select', () async {
    for (final requested in ['general', 'unselected']) {
      final chat = FakeChat();
      if (requested == 'general') chat.controller.select(requested);
      await chat.controller.refresh();
      expect(chat.controller.selectedChannel?.id, 1, reason: requested);
      expect(chat.controller.isChannelMissing, isFalse);
      expect(chat.opened[1]!.opens, 1);
      chat.controller.dispose();
    }
  });

  // #4232: bare /chat on a phone is the channel list, with no channel open,
  // so none is marked read and every unread count shows.
  test('selecting null opens no channel and closes the open one', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();

    chat.controller.select(null);
    expect(chat.controller.selectedChannel, isNull);
    expect(chat.controller.isChannelMissing, isFalse);
    expect(chat.opened[1]!.disposed, isTrue);
    expect(chat.controller.memberCount, 0);

    chat.controller.select('2');
    expect(chat.controller.selectedChannel?.name, 'random');
    chat.controller.dispose();
  });

  test('memberCount counts each account once, named or in a group', () async {
    final chat = FakeChat(
      members: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        ChatMember(
          groupId: 3,
          name: 'family',
          permissions: memberSet,
          users: const [
            ChatMemberUser(id: 7, username: 'ada'),
            ChatMemberUser(id: 8, username: 'bob'),
          ],
        ),
      ],
    );
    chat.controller.select('general');
    await chat.controller.refresh();

    expect(chat.controller.memberCount, 2);
    chat.controller.dispose();
  });

  // #2499: a link to a channel that doesn't exist, or that this account
  // isn't in, used to open general without a word.
  test('a link to a channel it cannot open says so, not general', () async {
    for (final requested in ['999', 'nonsense']) {
      final chat = FakeChat();
      chat.controller.select(requested);
      expect(
        chat.controller.isChannelMissing,
        isFalse,
        reason: 'not before the channels load',
      );
      await chat.controller.refresh();
      expect(chat.controller.selectedChannel, isNull, reason: requested);
      expect(chat.controller.isChannelMissing, isTrue, reason: requested);
      expect(chat.opened, isEmpty);
      expect(chat.controller.composerDisabledReason, isNotNull);

      chat.controller.select('general');
      expect(chat.controller.isChannelMissing, isFalse);
      expect(chat.controller.selectedChannel?.id, 1);
      chat.controller.dispose();
    }
  });

  test('a saved message is marked, and toggling it goes through', () async {
    final chat = FakeChat();
    chat.controller.select('1');
    await chat.controller.refresh();
    chat.opened[1]!.fakeEntries = [
      ChatTimelineMessage(
        message: message(5),
        state: ChatMessageState.ready,
        text: 'the address',
      ),
    ];

    expect(chat.controller.messageItems.single.isSaved, isFalse);
    expect(await chat.controller.toggleSaved('5'), isNull);
    expect(chat.opened[1]!.fakeSaved, {5});
    expect(chat.controller.messageItems.single.isSaved, isTrue);
    chat.controller.dispose();
  });

  test('a jump waits for its channel and is forgotten for another', () async {
    final chat = FakeChat();
    chat.controller.select('1');
    await chat.controller.refresh();

    chat.controller.jumpTo(2, 40);
    expect(chat.controller.channelJumpId, isNull, reason: 'not open yet');
    chat.controller.select('2');
    expect(chat.controller.channelJumpId, '40');
    expect(chat.controller.branchJumpId, isNull);
    chat.controller.clearJump();
    expect(chat.controller.channelJumpId, isNull);

    chat.controller.jumpTo(2, 41);
    chat.controller.select('1');
    chat.controller.select('2');
    expect(chat.controller.channelJumpId, isNull, reason: 'left for another');

    expect(chat.controller.channelNameOf(2), '#random');
    expect(chat.controller.channelNameOf(999), 'Chat');
    chat.controller.dispose();
  });

  test('switching channels disposes the old timeline', () async {
    final chat = FakeChat();
    chat.controller.select('1');
    await chat.controller.refresh();
    final general = chat.opened[1]!;

    chat.controller.select('2');
    expect(general.disposed, isTrue);
    expect(chat.controller.selectedChannel?.name, 'random');
    expect(chat.opened[2]!.opens, 1);

    chat.controller.dispose();
    expect(chat.opened[2]!.disposed, isTrue);
  });

  test('a send shows pending at once and leaves once stored', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    final timeline = chat.opened[1]!;
    final gate = Completer<void>();
    timeline.onSend = (_) => gate.future;

    final sending = chat.controller.send('hi');
    expect(chat.controller.outboundSends.single.text, 'hi');
    expect(chat.controller.outboundSends.single.failed, isFalse);
    expect(chat.controller.messageItems, isEmpty);

    gate.complete();
    await sending;
    expect(timeline.sent, ['hi']);
    expect(chat.controller.outboundSends, isEmpty);
    chat.controller.dispose();
  });

  // #3254: a draft belongs to one channel on one Quark, and to this app
  // session. Disposing the controller is leaving the page.
  test('drafts stay per channel and per device for the session', () async {
    ChatController.clearSessionDrafts();
    addTearDown(ChatController.clearSessionDrafts);
    final live = <ChatController>[];
    final counts = <ChatUnreadController>[];
    addTearDown(() {
      for (final controller in live) {
        controller.dispose();
      }
      for (final unread in counts) {
        unread.dispose();
      }
    });

    ChatController open(String device) {
      final unread = ChatUnreadController(
        listChannels: () async => [...fakeChannels],
        markRead: (channelId, messageId) async => ChatReadMarker(
          channelId: channelId,
          lastReadMessageId: messageId,
          unreadCount: 0,
        ),
        currentUserId: () => 7,
        events: const Stream.empty(),
      );
      counts.add(unread);
      final controller = ChatController(
        listChannels: () async => [...fakeChannels],
        listMembers: (_) async => const [],
        messagesFor: FakeChatMessages.new,
        isUnlocked: () => true,
        currentUserId: () => 7,
        events: const Stream.empty(),
        unread: unread,
        deviceKey: () => device,
      );
      live.add(controller);
      return controller;
    }

    final first = open('quark-a');
    first.select('1');
    await first.refresh();
    first.setDraft(1, 'from general');
    first.setDraft(2, 'from random');
    live.remove(first);
    first.dispose();

    final second = open('quark-a');
    expect(second.draftFor(1), 'from general');
    expect(second.draftFor(2), 'from random');

    second.setDraft(2, '');
    expect(second.draftFor(1), 'from general');
    expect(second.draftFor(2), isEmpty);

    second.select('1');
    await second.refresh();
    await second.send('from general');
    expect(second.draftFor(1), isEmpty);
    expect(second.draftFor(2), isEmpty);

    final other = open('quark-b');
    other.setDraft(1, 'on the other quark');
    expect(second.draftFor(1), isEmpty);
    expect(other.draftFor(1), 'on the other quark');
    expect(other.draftFor(2), isEmpty);
  });

  test('a failed send is kept for retry or discard', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    final timeline = chat.opened[1]!;
    timeline.onSend = (_) async => throw const MessageException('offline');

    await chat.controller.send('hi');
    final failed = chat.controller.outboundSends.single;
    expect(failed.text, 'hi');
    expect(Errors.message(failed.error, 'send the message'), 'Offline.');
    expect(chat.controller.messageItems, isEmpty);

    timeline.onSend = null;
    await chat.controller.retry(failed.id);
    expect(timeline.sent, ['hi', 'hi']);
    expect(chat.controller.outboundSends, isEmpty);

    timeline.onSend = (_) async => throw Exception('down');
    await chat.controller.send('again');
    chat.controller.discard(chat.controller.outboundSends.single.id);
    expect(chat.controller.outboundSends, isEmpty);
    chat.controller.dispose();
  });

  // #3531: a retry encrypts again, so it is the client message id, the same
  // on every attempt, that lets the Quark answer a send it already stored.
  // Each send gets its own.
  test('a retry sends under the first attempt\'s client message id', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    final timeline = chat.opened[1]!;
    timeline.onSend = (_) async => throw Exception('timed out');

    await chat.controller.send('hi');
    await chat.controller.send('there');
    final failed = chat.controller.outboundSends;
    timeline.onSend = null;
    await chat.controller.retry(failed.first.id);

    final ids = timeline.sentClientIds;
    expect(timeline.sent, ['hi', 'there', 'hi']);
    expect(ids.every((id) => id != null && id.length == 32), isTrue);
    expect(ids[2], ids[0]);
    expect(ids[1], isNot(ids[0]));
    expect(failed.first.clientMessageId, ids[0]);
    chat.controller.dispose();
  });

  // #3370 review: the composer clears on send because a failed send stays on
  // screen with its own retry. Leaving chat with it still failed puts it
  // back in the channel's draft, ahead of what was typed since.
  test('a failed send left behind returns to its draft', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    final timeline = chat.opened[1]!;
    timeline.onSend = (_) async => throw const MessageException('offline');

    await chat.controller.send('lost?');
    expect(chat.controller.outboundSends.single.text, 'lost?');
    expect(chat.controller.draftFor(1), isEmpty);

    chat.controller.setDraft(1, 'typed after');
    chat.controller.dispose();

    final again = FakeChat();
    expect(again.controller.draftFor(1), 'lost?\ntyped after');
    again.controller.dispose();
  });

  // #3253: three sends while offline each fail on their own. Retrying one
  // delivers that message once and leaves the other two failed.
  test(
    'three offline sends each fail, and retrying one delivers only it',
    () async {
      final chat = FakeChat();
      chat.controller.select('general');
      await chat.controller.refresh();
      final timeline = chat.opened[1]!;
      timeline.onSend = (_) async => throw const MessageException('offline');

      await Future.wait([
        chat.controller.send('one'),
        chat.controller.send('two'),
        chat.controller.send('three'),
      ]);

      final failed = chat.controller.outboundSends;
      expect(failed.map((send) => send.text), ['one', 'two', 'three']);
      expect(failed.map((send) => send.id).toSet(), hasLength(3));
      expect(failed.every((send) => send.failed), isTrue);
      expect(
        chat.controller.messageItems.where(
          (item) => item.id.startsWith('pending_'),
        ),
        isEmpty,
      );

      final attempts = [...timeline.sent];
      timeline.onSend = null;
      await chat.controller.retry(failed[1].id);

      expect(timeline.sent.skip(attempts.length), ['two']);
      expect(timeline.sent.where((text) => text == 'one'), ['one']);
      expect(timeline.sent.where((text) => text == 'three'), ['three']);
      expect(chat.controller.outboundSends.map((send) => send.text), [
        'one',
        'three',
      ]);
      chat.controller.dispose();
    },
  );

  test('locked chat opens nothing until unlocked', () async {
    final chat = FakeChat(unlocked: false);
    chat.controller.select('general');
    await chat.controller.refresh();
    expect(chat.controller.isLocked, isTrue);
    expect(chat.opened[1]!.opens, 0);

    await chat.controller.unlock('wrong');
    expect(chat.controller.unlockError, isNotNull);
    expect(chat.controller.isLocked, isTrue);

    await chat.controller.unlock('right');
    expect(chat.controller.isLocked, isFalse);
    expect(chat.controller.unlockError, isNull);
    expect(chat.opened[1]!.opens, 1);
    chat.controller.dispose();
  });

  test('the permission set arrives with the channel list', () async {
    final chat = FakeChat(
      channels: const [
        ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 2,
          name: 'news',
          permissions: {ChatPermission.readMessages},
        ),
      ],
    );
    chat.controller.select('general');
    await chat.controller.refresh();
    expect(chat.controller.selectedPermissions, memberSet);
    expect(
      chat.controller.selectedPermissions.contains(ChatPermission.sendMessages),
      isTrue,
    );
    expect(chat.controller.composerDisabledReason, isNull);

    chat.waiting.add(1);
    chat.keys.notifyListeners();
    expect(chat.controller.isWaitingForKey, isTrue);

    chat.controller.select('2');
    expect(chat.controller.selectedPermissions, {ChatPermission.readMessages});
    expect(
      chat.controller.selectedPermissions.contains(ChatPermission.sendMessages),
      isFalse,
    );
    chat.controller.dispose();
  });

  test('a live downgrade disables sending in place', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    expect(
      chat.controller.selectedPermissions.contains(ChatPermission.sendMessages),
      isTrue,
    );

    chat.channels = [
      const ChatChannel(
        id: 1,
        name: 'general',
        isDefault: true,
        permissions: {ChatPermission.readMessages},
      ),
      ...chat.channels.skip(1),
    ];
    chat.events.add(
      const FileEvent(
        kind: 'chat_channel_changed',
        path: '',
        data: {'channelId': 1},
      ),
    );
    await pumpEventQueue();

    expect(chat.controller.selectedChannel?.id, 1);
    expect(
      chat.controller.selectedPermissions.contains(ChatPermission.sendMessages),
      isFalse,
    );
    expect(chat.opened[1]!.disposed, isFalse);
    chat.controller.dispose();
  });

  test('losing every permission on the open channel falls back', () async {
    final chat = FakeChat();
    chat.controller.select('2');
    await chat.controller.refresh();
    expect(chat.controller.selectedChannel?.name, 'random');

    chat.channels = chat.channels.take(1).toList();
    chat.events.add(
      const FileEvent(
        kind: 'chat_channel_changed',
        path: '',
        data: {'channelId': 2},
      ),
    );
    await pumpEventQueue();

    expect(chat.controller.selectedChannel?.name, 'general');
    expect(chat.opened[2]!.disposed, isTrue);
    chat.controller.dispose();
  });

  test('a manage-only set gets members, no timeline and no wait', () async {
    final chat = FakeChat(
      channels: const [
        ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 3,
          name: 'ops',
          permissions: {ChatPermission.manageMembers},
        ),
      ],
    )..waiting.add(3);
    chat.controller.select('3');
    await chat.controller.refresh();

    expect(chat.controller.selectedChannel?.name, 'ops');
    expect(chat.opened.containsKey(3), isFalse);
    expect(chat.controller.isWaitingForKey, isFalse);
    expect(chat.controller.messageItems, isEmpty);
    expect(chat.controller.memberItems, isNotEmpty);

    // Given read_messages, the timeline opens in place.
    chat.channels = [
      chat.channels.first,
      const ChatChannel(
        id: 3,
        name: 'ops',
        permissions: {
          ChatPermission.readMessages,
          ChatPermission.manageMembers,
        },
      ),
    ];
    chat.events.add(
      const FileEvent(
        kind: 'chat_channel_changed',
        path: '',
        data: {'channelId': 3},
      ),
    );
    await pumpEventQueue();
    expect(chat.opened[3]!.opens, 1);
    expect(chat.controller.isWaitingForKey, isTrue);
    chat.controller.dispose();
  });

  test('deletes a message in the open channel', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();

    expect(await chat.controller.deleteMessage('12'), isNull);
    expect(await chat.controller.deleteMessage('pending_0'), isNull);
    expect(chat.opened[1]!.deleted, [12]);
    expect(chat.controller.currentUserKey, '7');
    chat.controller.dispose();
  });

  test('maps the timeline newest first, with every state', () async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    chat.opened[1]!.fakeEntries = [
      ChatTimelineSystem(
        event: event(ChatChannelEvent.keyCreated, {'version': 1}),
        isVerified: true,
      ),
      ChatTimelineMessage(
        message: message(1),
        state: ChatMessageState.ready,
        text: 'one',
      ),
      ChatTimelineMessage(
        message: message(2, author: 9),
        state: ChatMessageState.waiting,
      ),
      ChatTimelineMessage(
        message: message(3),
        state: ChatMessageState.unreadable,
      ),
      ChatTimelineMessage(message: message(4), state: ChatMessageState.deleted),
    ];

    final items = chat.controller.messageItems;
    expect(items.map((i) => i.kind), [
      ChatMessageKind.deleted,
      ChatMessageKind.text,
      ChatMessageKind.waitingForKey,
      ChatMessageKind.text,
      ChatMessageKind.system,
    ]);
    expect(items[1].body, ChatController.unreadableBody);
    expect(items[1].isUnverified, isTrue);
    expect(items[2].authorName, 'Former member');
    expect(items[3].body, 'one');
    expect(items[4].body, 'ada set up encryption for this channel');
    expect(items[4].id, 'event_3');
    chat.controller.dispose();
  });

  test('system lines read as sentences', () {
    String name(int id) => {7: 'ada', 9: 'bob'}[id] ?? 'Former member';
    String say(ChatChannelEvent e) => ChatController.systemSentence(e, name);

    expect(
      say(
        event(ChatChannelEvent.memberSet, {
          'userId': 9,
          'name': 'bob',
          'permissions': [
            'read_messages',
            'send_messages',
            'add_reactions',
            'attach_files',
            'mention_everyone',
            'delete_messages',
            'manage_reactions',
            'manage_members',
          ],
        }),
      ),
      'ada gave bob Moderator',
    );
    expect(
      say(
        event(ChatChannelEvent.memberSet, {
          'userId': 9,
          'name': 'bob',
          'permissions': ['manage_members'],
        }),
      ),
      'ada changed what bob can do',
    );
    expect(
      say(
        event(ChatChannelEvent.memberRemoved, {
          'userId': 9,
          'name': 'bob',
        }, actor: 9),
      ),
      'bob left the channel',
    );
    expect(
      say(
        event(ChatChannelEvent.memberRemoved, {'groupId': 4, 'name': 'family'}),
      ),
      'ada removed family',
    );
    expect(
      say(event(ChatChannelEvent.keyCreated, {'version': 2})),
      'ada made a new key for this channel',
    );
    expect(
      say(event(ChatChannelEvent.retentionSet, {'days': 30})),
      'ada set messages to delete after 30 days',
    );
    expect(
      say(event(ChatChannelEvent.retentionSet, {'days': 0})),
      'ada turned off auto-delete, so messages are kept',
    );
  });

  test('chat_channel_changed reloads the channels', () async {
    var calls = 0;
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    chat.controller.addListener(() => calls++);

    chat.events.add(
      const FileEvent(
        kind: 'chat_channel_changed',
        path: '',
        data: {'channelId': 1},
      ),
    );
    await pumpEventQueue();
    expect(calls, greaterThan(0));
    chat.controller.dispose();
  });

  // #2563: deleting an account, or changing a profile picture, publishes
  // account_changed, which chat ignored, so the old picture stayed.
  test('account_changed reloads the members and channels', () async {
    final chat = FakeChat(
      members: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        const ChatMember(
          userId: 8,
          name: 'bob',
          permissions: memberSet,
          avatarUpdatedAt: 5,
        ),
      ],
    );
    chat.controller.select('2');
    await chat.controller.refresh();
    expect(chat.controller.avatarVersionOf(8), 5);
    final loads = chat.memberLoads;

    chat.members = [ChatMember(userId: 7, name: 'ada', permissions: ownerSet)];
    chat.channels.removeWhere((c) => c.id == 2);
    chat.channels.add(
      ChatChannel(
        id: 2,
        name: 'renamed',
        isPrivate: true,
        permissions: ownerSet,
      ),
    );
    chat.events.add(
      const FileEvent(kind: 'account_changed', path: '', data: {'userId': 8}),
    );
    await pumpEventQueue();

    expect(chat.memberLoads, loads + 1);
    expect(chat.controller.avatarVersionOf(8), isNull);
    expect(chat.controller.nameOf(8), 'Former member');
    expect(chat.controller.selectedChannel?.name, 'renamed');
    chat.controller.dispose();
  });

  // #2763: a resync means the socket dropped events, chat ones among them,
  // so the channels and the open channel's members are fetched again.
  test('resync reloads the members and channels', () async {
    final chat = FakeChat();
    chat.controller.select('2');
    await chat.controller.refresh();
    final loads = chat.memberLoads;

    chat.channels.removeWhere((c) => c.id == 2);
    chat.channels.add(
      ChatChannel(
        id: 2,
        name: 'renamed',
        isPrivate: true,
        permissions: ownerSet,
      ),
    );
    chat.events.add(const FileEvent(kind: 'resync', path: ''));
    await pumpEventQueue();

    expect(chat.memberLoads, loads + 1);
    expect(chat.controller.selectedChannel?.name, 'renamed');
    chat.controller.dispose();
  });

  test('members map to the list, groups with their accounts', () async {
    final chat = FakeChat(
      members: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        const ChatMember(
          groupId: 4,
          name: 'family',
          permissions: memberSet,
          users: [ChatMemberUser(id: 9, username: 'bob', avatarUpdatedAt: 5)],
        ),
      ],
    );
    chat.controller.select('general');
    await chat.controller.refresh();

    final items = chat.controller.memberItems;
    expect(items[0].permissions, ownerSet);
    expect(items[1].permissions, memberSet);
    expect(items[1].id, 'group_4');
    expect(items[1].isGroup, isTrue);
    expect(items[1].members.single.name, 'bob');
    expect(chat.controller.nameOf(9), 'bob');
    expect(chat.controller.avatarVersionOf(9), 5);

    chat.controller.toggleGroup('group_4');
    expect(chat.controller.expandedGroupIds, {'group_4'});
    chat.controller.dispose();
  });

  group('channel management (#2422)', () {
    test('creating lists the channel and makes its first key', () async {
      final chat = FakeChat();
      chat.controller.select('general');
      await chat.controller.refresh();

      final created = await chat.controller.createChannel('design', 'Mockups');

      expect(created?.name, 'design');
      expect(chat.calls, ['create design "Mockups"', 'ensure keys 12']);
      expect(chat.controller.channels.map((c) => c.name), contains('design'));
      expect(chat.controller.isSaving, isFalse);
      expect(chat.controller.saveError, isNull);
      chat.controller.dispose();
    });

    // #2501: a new channel was always private, with no say in it.
    test('a public channel gives everyone the Member set', () async {
      final chat = FakeChat();
      await chat.controller.refresh();

      final created = await chat.controller.createChannel(
        'design',
        '',
        isPrivate: false,
      );

      expect(created?.name, 'design');
      expect(chat.calls, [
        'create design ""',
        'ensure keys 12',
        'principals',
        'set 12 user=null group=1 Member',
        'sign 43 user=null $memberSet',
      ]);
      expect(chat.controller.saveError, isNull);
      chat.controller.dispose();
    });

    test('a channel that could not open to everyone still opens', () async {
      final chat = FakeChat()..setFailWith = const ApiException(500);
      await chat.controller.refresh();

      final channel = await chat.controller.createChannel(
        'design',
        '',
        isPrivate: false,
      );

      expect(channel?.name, 'design', reason: 'it was created');
      expect(chat.controller.saveError, isA<ApiException>());
      chat.controller.dispose();
    });

    test('a taken name reads as such', () async {
      final chat = FakeChat()..failWith = const ApiException(409);
      await chat.controller.refresh();

      expect(await chat.controller.createChannel('random', ''), isNull);
      expect(
        Errors.chatChannel(chat.controller.saveError, 'create the channel'),
        Errors.chatChannelNameTaken,
      );
      expect(chat.calls, ['create random ""'], reason: 'no key without one');

      chat.controller.clearSaveError();
      expect(chat.controller.saveError, isNull);
      chat.controller.dispose();
    });

    test('renaming changes the open channel', () async {
      final chat = FakeChat();
      chat.controller.select('2');
      await chat.controller.refresh();

      expect(await chat.controller.updateChannel('ideas', 'Anything'), isTrue);
      expect(chat.calls, ['update 2 ideas "Anything"']);
      expect(chat.controller.selectedChannel?.name, 'ideas');
      expect(chat.controller.selectedChannel?.topic, 'Anything');
      chat.controller.dispose();
    });

    test('setting slow mode sends it with the name and topic', () async {
      final chat = FakeChat();
      chat.controller.select('2');
      await chat.controller.refresh();

      expect(
        await chat.controller.updateChannel('random', '', slowModeSeconds: 60),
        isTrue,
      );
      expect(chat.calls, ['update 2 random "" slow 60']);
      expect(chat.controller.selectedChannel?.slowModeSeconds, 60);
      chat.controller.dispose();
    });

    test('setting auto-delete signs the line it recorded', () async {
      final chat = FakeChat();
      chat.controller.select('2');
      await chat.controller.refresh();
      expect(chat.controller.canSetRetention, isTrue);

      expect(await chat.controller.setRetention(30), isTrue);
      expect(chat.calls, ['retention 2 30', 'sign event 44']);
      expect(chat.controller.selectedChannel?.retentionDays, 30);
      chat.controller.dispose();
    });

    test(
      'an auto-delete line that says something else is not signed',
      () async {
        final chat = FakeChat()
          ..retentionEvent = ChatChannelEvent(
            id: 45,
            channelId: 2,
            kind: ChatChannelEvent.retentionSet,
            actorId: 7,
            payload: '{"days":1}',
            createdAt: DateTime.utc(2026, 9, 25),
          );
        chat.controller.select('2');
        await chat.controller.refresh();

        expect(await chat.controller.setRetention(90), isTrue);
        expect(chat.calls, ['retention 2 90']);
        chat.controller.dispose();
      },
    );

    test('a refused auto-delete change keeps the error', () async {
      final chat = FakeChat()..failWith = const ApiException(403);
      chat.controller.select('2');
      await chat.controller.refresh();

      expect(await chat.controller.setRetention(7), isFalse);
      expect(chat.controller.saveError, isA<ApiException>());
      expect(chat.controller.selectedChannel?.retentionDays, 0);
      chat.controller.dispose();
    });

    test('deleting falls back to general', () async {
      final chat = FakeChat();
      chat.controller.select('2');
      await chat.controller.refresh();

      expect(await chat.controller.deleteChannel(), isTrue);
      expect(chat.calls, ['delete 2']);
      expect(chat.controller.selectedChannel?.id, 1);
      expect(chat.opened[2]!.disposed, isTrue);
      chat.controller.dispose();
    });

    test('leaving removes your row, signs it, and falls back', () async {
      final chat = FakeChat();
      chat.controller.select('2');
      await chat.controller.refresh();
      expect(chat.controller.canLeaveSelected, isTrue);

      expect(await chat.controller.leaveChannel(), isTrue);
      // The removal is what makes the Quark ask the members who stay to
      // rotate the key; the leaver signs the event from outside.
      expect(chat.calls, ['remove 2 user=7 group=null', 'sign 42 user=7 null']);
      expect(chat.controller.selectedChannel?.id, 1);
      chat.controller.dispose();
    });

    test('a refused leave keeps the channel and its reason', () async {
      final chat = FakeChat()
        ..failWith = const MessageException(
          'this would leave no one who can manage the channel',
        );
      chat.controller.select('2');
      await chat.controller.refresh();

      expect(await chat.controller.leaveChannel(), isFalse);
      expect(
        Errors.message(chat.controller.saveError, 'leave the channel'),
        'This would leave no one who can manage the channel.',
      );
      expect(chat.controller.selectedChannel?.id, 2);
      chat.controller.dispose();
    });

    test('general and group-only membership have no leave', () async {
      final chat = FakeChat(
        members: const [
          ChatMember(
            groupId: 1,
            name: 'everyone',
            permissions: memberSet,
            builtin: true,
          ),
        ],
      );
      chat.controller.select('general');
      await chat.controller.refresh();
      expect(chat.controller.canLeaveSelected, isFalse);

      chat.controller.select('2');
      await chat.controller.refresh();
      expect(
        chat.controller.canLeaveSelected,
        isFalse,
        reason: 'no row of your own to remove',
      );
      chat.controller.dispose();
    });

    test('manage_channel and manage_members gate settings apart', () async {
      final chat = FakeChat(
        channels: [
          ...fakeChannels,
          const ChatChannel(
            id: 3,
            name: 'ops',
            permissions: {ChatPermission.manageMembers},
          ),
        ],
      );
      chat.controller.select('general');
      await chat.controller.refresh();
      expect(chat.controller.canManageSelected, isFalse);
      expect(chat.controller.canManageMembers, isFalse);

      chat.controller.select('2');
      expect(chat.controller.canManageSelected, isTrue);
      expect(chat.controller.canManageMembers, isTrue);

      // A delegated manager changes members, not the channel.
      chat.controller.select('3');
      expect(chat.controller.canManageSelected, isFalse);
      expect(chat.controller.canManageMembers, isTrue);
      expect(chat.controller.managingPermissions, {
        ChatPermission.manageMembers,
      });

      final admin = FakeChat(isAdmin: true);
      admin.controller.select('general');
      await admin.controller.refresh();
      expect(admin.controller.canManageSelected, isTrue);
      expect(admin.controller.managingPermissions, ownerSet);
      chat.controller.dispose();
      admin.controller.dispose();
    });

    test(
      'an admin sees other channels apart, without their messages',
      () async {
        final chat = FakeChat(
          isAdmin: true,
          otherChannels: const [
            ChatChannel(id: 9, name: 'payroll', isPrivate: true),
          ],
        );
        chat.controller.select('9');
        await chat.controller.refresh();

        expect(chat.calls, ['list all']);
        expect(chat.controller.channelItems.map((c) => c.id), ['1', '2']);
        expect(chat.controller.otherChannelItems.map((c) => c.id), ['9']);
        expect(chat.controller.selectedChannel?.id, 9);
        expect(chat.opened[9], isNull, reason: 'never opened for reading');
        expect(chat.controller.messageItems, isEmpty);
        expect(
          chat.controller.selectedPermissions.contains(
            ChatPermission.sendMessages,
          ),
          isFalse,
        );
        expect(chat.controller.selectedPermissions, isEmpty);
        expect(chat.controller.canManageSelected, isTrue);
        expect(chat.controller.canLeaveSelected, isFalse);
        chat.controller.dispose();
      },
    );

    test('removing a member signs the event and reloads', () async {
      final chat = FakeChat(
        members: [
          ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
          const ChatMember(userId: 8, name: 'bob', permissions: memberSet),
          const ChatMember(
            groupId: 4,
            name: 'ops',
            permissions: {ChatPermission.manageMembers},
          ),
        ],
      );
      chat.controller.select('2');
      await chat.controller.refresh();
      chat.calls.clear();

      expect(chat.controller.memberReads('8'), isTrue);
      expect(chat.controller.memberReads('group_4'), isFalse);
      expect(await chat.controller.removeMember('8'), isNull);
      expect(await chat.controller.removeMember('group_4'), isNull);
      expect(chat.calls, [
        'remove 2 user=8 group=null',
        'sign 42 user=8 null',
        'remove 2 user=null group=4',
        'sign 42 user=null null',
      ]);
      chat.controller.dispose();
    });
  });

  // #2497: there was no way to message one person.
  group('message someone (#2497)', () {
    test('offers every other account, not groups or yourself', () async {
      final chat = FakeChat();
      await chat.controller.refresh();

      await chat.controller.loadPeople();

      expect(chat.controller.people.map((p) => p.name), ['bob', 'cy']);
      expect(chat.controller.peopleError, isNull);
      expect(chat.controller.isLoadingPeople, isFalse);
      chat.controller.dispose();
    });

    test('people that will not load say why', () async {
      final chat = FakeChat()..failWith = const ApiException(500);

      await chat.controller.loadPeople();

      expect(chat.controller.people, isEmpty);
      expect(chat.controller.peopleError, isA<ApiException>());
      chat.controller.dispose();
    });

    // #2423: a direct message, opened by the Quark for the set of people.
    test('opens a direct message with them and sets up its key', () async {
      final chat = FakeChat();
      await chat.controller.refresh();
      chat.calls.clear();

      final channel = await chat.controller.startConversation({8, 9});

      expect(channel?.isDirect, isTrue);
      expect(chat.calls, ['open dm 8,9', 'ensure keys ${channel?.id}']);
      expect(chat.controller.directMessageItems.map((c) => c.name), [
        'bob, cy',
      ]);
      expect(
        chat.controller.channelItems.map((c) => c.id),
        isNot(contains('${channel?.id}')),
        reason: 'a direct message is listed apart',
      );
      chat.controller.dispose();
    });

    test('messages a member from the member list', () async {
      final chat = FakeChat();
      await chat.controller.refresh();

      final first = await chat.controller.messageMember('8');
      final again = await chat.controller.messageMember('8');

      expect(again?.id, first?.id);
      expect(await chat.controller.messageMember('group_1'), isNull);
      chat.controller.dispose();
    });

    // #2423: adding someone opens a new conversation that says so.
    test(
      'adding people forks a new conversation that opens with a line',
      () async {
        final chat = FakeChat();
        await chat.controller.refresh();
        await chat.controller.loadPeople();
        final pair = await chat.controller.startConversation({8});
        chat.controller.select('${pair?.id}');
        await chat.controller.refresh();
        expect(chat.controller.peopleToAdd.map((p) => p.name), ['cy']);
        chat.calls.clear();

        final group = await chat.controller.addPeople({9});

        expect(chat.calls.first, 'open dm 8,9 from ${pair?.id}');
        expect(group?.forked, isTrue);
        chat.controller.select('${group?.id}');
        await chat.controller.refresh();
        chat.opened[group!.id]!.hasOlder = false;
        final items = chat.controller.messageItems;
        expect(items.last.id, ChatController.forkLineId);
        expect(items.last.kind, ChatMessageKind.system);
        expect(
          items.last.body,
          'ada started this conversation by adding people to an earlier one. '
          'Messages from before stay there.',
        );
        expect(chat.controller.directMessageItems.last.unreadCount, 0);

        // Until the oldest message is loaded, the line waits at the top.
        chat.opened[group.id]!.hasOlder = true;
        expect(
          chat.controller.messageItems.map((i) => i.id),
          isNot(contains(ChatController.forkLineId)),
        );

        chat.controller.select('${pair?.id}');
        await chat.controller.refresh();
        chat.opened[pair!.id]!.hasOlder = false;
        expect(
          chat.controller.messageItems.map((i) => i.id),
          isNot(contains(ChatController.forkLineId)),
          reason: 'the conversation it came from has no line',
        );
        chat.controller.dispose();
      },
    );

    test('an admin manages nothing in a direct message', () async {
      final chat = FakeChat(isAdmin: true);
      await chat.controller.refresh();
      final dm = await chat.controller.startConversation({8});
      chat.controller.select('${dm?.id}');
      await chat.controller.refresh();

      expect(chat.controller.canManageSelected, isFalse);
      expect(chat.controller.canManageMembers, isFalse);
      expect(chat.controller.canLeaveSelected, isFalse);
      expect(chat.controller.titleOf(dm!), 'bob');
      chat.controller.dispose();
    });
  });

  group('encryption status (#2495)', () {
    ChatTimelineSystem key(int version, {bool verified = true, int id = 3}) =>
        ChatTimelineSystem(
          event: ChatChannelEvent(
            id: id,
            channelId: 1,
            kind: ChatChannelEvent.keyCreated,
            actorId: 7,
            payload: jsonEncode({'version': version}),
            createdAt: DateTime.utc(2026, 9, 25, 9, id),
          ),
          isVerified: verified,
        );

    Future<FakeChat> open(List<ChatTimelineEntry> entries) async {
      final chat = FakeChat()..entries[1] = entries;
      chat.controller.select('general');
      await chat.controller.refresh();
      return chat;
    }

    test('a healthy channel has nothing to say', () async {
      final chat = await open([
        key(1),
        ChatTimelineMessage(
          message: message(1),
          state: ChatMessageState.ready,
          text: 'hi',
        ),
      ]);
      expect(chat.controller.encryptionStatus, isNull);
      chat.controller.dispose();
    });

    test('an admin waiting for the key can regenerate it', () async {
      final chat = FakeChat(isAdmin: true)..waiting.add(1);
      chat.controller.select('general');
      await chat.controller.refresh();
      chat.calls.clear();

      expect(chat.controller.canRegenerateKey, isTrue);
      expect(await chat.controller.regenerateKey(), isNull);
      expect(chat.calls, ['regenerate keys 1']);
      expect(chat.controller.isWaitingForKey, isFalse);
      expect(chat.controller.canRegenerateKey, isFalse);
      chat.controller.dispose();
    });

    test('a member waiting for the key cannot regenerate it', () async {
      final chat = FakeChat()..waiting.add(1);
      chat.controller.select('general');
      await chat.controller.refresh();

      expect(chat.controller.canRegenerateKey, isFalse);
      expect(await chat.controller.regenerateKey(), isNull);
      expect(chat.calls, isEmpty);
      expect(chat.controller.isWaitingForKey, isTrue);
      chat.controller.dispose();
    });

    test(
      'regenerating reports a failure and leaves the channel waiting',
      () async {
        final chat = FakeChat(isAdmin: true)
          ..waiting.add(1)
          ..failWith = Exception('no');
        chat.controller.select('general');
        await chat.controller.refresh();
        chat.calls.clear();

        final error = await chat.controller.regenerateKey();
        expect(error, isA<Exception>());
        expect(chat.controller.isWaitingForKey, isTrue);
        expect(chat.controller.isRegeneratingKey, isFalse);
        chat.controller.dispose();
      },
    );

    test('waiting for the key comes first', () async {
      final chat = FakeChat()
        ..waiting.add(1)
        ..entries[1] = [key(1, verified: false)];
      chat.controller.select('general');
      await chat.controller.refresh();
      expect(
        chat.controller.encryptionStatus,
        ChatEncryptionStatus.waitingForKey,
      );
      chat.controller.dispose();
    });

    test(
      'an unverified current key says so; a later good one clears it',
      () async {
        final chat = await open([key(1), key(2, verified: false, id: 4)]);
        expect(
          chat.controller.encryptionStatus,
          ChatEncryptionStatus.unverifiedKey,
        );

        chat.opened[1]!.fakeEntries = [
          key(1),
          key(2, verified: false, id: 4),
          key(3, id: 5),
        ];
        expect(chat.controller.encryptionStatus, isNull);
        chat.controller.dispose();
      },
    );

    test('older messages without a key read as hidden history', () async {
      final chat = await open([
        ChatTimelineMessage(
          message: message(1),
          state: ChatMessageState.waiting,
        ),
        ChatTimelineMessage(
          message: message(2),
          state: ChatMessageState.ready,
          text: 'new',
        ),
      ]);
      expect(
        chat.controller.encryptionStatus,
        ChatEncryptionStatus.unreadableHistory,
      );
      chat.controller.dispose();
    });

    test('a manage-only channel never waits or warns', () async {
      final chat =
          FakeChat(
              channels: const [
                ChatChannel(
                  id: 3,
                  name: 'ops',
                  permissions: {ChatPermission.manageMembers},
                ),
              ],
            )
            ..waiting.add(3)
            ..entries[3] = [key(1, verified: false)];
      chat.controller.select('3');
      await chat.controller.refresh();
      expect(chat.controller.encryptionStatus, isNull);
      chat.controller.dispose();
    });

    test('key lines are marked as encryption events', () async {
      final chat = await open([
        key(1),
        ChatTimelineSystem(
          event: event(ChatChannelEvent.memberRemoved, {'name': 'bob'}),
          isVerified: true,
        ),
      ]);
      final items = chat.controller.messageItems;
      expect(items.map((i) => i.isEncryptionEvent), [false, true]);
      chat.controller.dispose();
    });

    test('check again asks for the key and reports while it runs', () async {
      final chat = FakeChat()..waiting.add(1);
      chat.controller.select('general');
      await chat.controller.refresh();
      chat.calls.clear();

      final checking = chat.controller.checkKey();
      expect(chat.controller.isCheckingKey, isTrue);
      await checking;
      expect(chat.controller.isCheckingKey, isFalse);
      expect(chat.calls, ['ensure keys 1']);
      chat.controller.dispose();
    });
  });

  group('unread counts and read markers (#2424)', () {
    ChatTimelineMessage entry(int id, {int author = 8}) => ChatTimelineMessage(
      message: message(id, author: author),
      state: ChatMessageState.ready,
      text: 'm$id',
    );

    Future<FakeChat> open({int generalUnread = 2}) async {
      final chat = FakeChat(
        channels: [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
            unreadCount: generalUnread,
          ),
          ChatChannel(
            id: 2,
            name: 'random',
            permissions: ownerSet,
            unreadCount: 5,
          ),
        ],
      );
      chat.entries[1] = [entry(11), entry(12)];
      chat.entries[2] = [entry(30)];
      chat.controller.select('general');
      await chat.controller.refresh();
      return chat;
    }

    int unreadOf(FakeChat chat, String id) =>
        chat.controller.channelItems.firstWhere((c) => c.id == id).unreadCount;

    test('each channel item carries its unread count', () async {
      final chat = await open();

      expect(unreadOf(chat, '1'), 2);
      expect(unreadOf(chat, '2'), 5);
      expect(chat.marked, isEmpty, reason: 'nothing is in view yet');
      chat.controller.dispose();
    });

    test('viewing the bottom sends the marker once and clears it', () async {
      final chat = await open();
      var notified = 0;
      chat.controller.addListener(() => notified++);

      chat.controller.setAtBottom(true);
      chat.controller.setAtBottom(true);
      await pumpEventQueue();

      expect(chat.marked, ['1 12']);
      expect(unreadOf(chat, '1'), 0);
      expect(unreadOf(chat, '2'), 5);
      expect(notified, greaterThan(0));

      // Scrolling away and back to the same newest message sends nothing.
      chat.controller.setAtBottom(false);
      chat.controller.setAtBottom(true);
      await pumpEventQueue();
      expect(chat.marked, ['1 12']);
      chat.controller.dispose();
    });

    test('a message arriving at the bottom moves the marker; one arriving '
        'while scrolled up waits', () async {
      final chat = await open();
      chat.controller.setAtBottom(true);
      await pumpEventQueue();

      chat.opened[1]!.setEntries([entry(11), entry(12), entry(13)]);
      await pumpEventQueue();
      expect(chat.marked, ['1 12', '1 13']);

      chat.controller.setAtBottom(false);
      chat.opened[1]!.setEntries([entry(11), entry(12), entry(13), entry(14)]);
      await pumpEventQueue();
      expect(chat.marked, ['1 12', '1 13']);

      chat.controller.setAtBottom(true);
      await pumpEventQueue();
      expect(chat.marked, ['1 12', '1 13', '1 14']);
      chat.controller.dispose();
    });

    test('the marker never moves backward from this client', () async {
      final chat = await open();
      chat.controller.setAtBottom(true);
      await pumpEventQueue();

      // The newest message drops out of the loaded window.
      chat.opened[1]!.setEntries([entry(11)]);
      await pumpEventQueue();

      expect(chat.marked, ['1 12']);
      chat.controller.dispose();
    });

    test('another channel starts unmarked until its list reports', () async {
      final chat = await open();
      chat.controller.setAtBottom(true);
      await pumpEventQueue();

      chat.controller.select('2');
      await pumpEventQueue();
      expect(chat.marked, ['1 12']);

      chat.controller.setAtBottom(true);
      await pumpEventQueue();
      expect(chat.marked, ['1 12', '2 30']);
      expect(unreadOf(chat, '2'), 0);
      chat.controller.dispose();
    });

    test('nothing is marked while locked or searching', () async {
      final locked = FakeChat(unlocked: false);
      locked.entries[1] = [entry(11)];
      locked.controller.select('general');
      await locked.controller.refresh();
      locked.controller.setAtBottom(true);
      await pumpEventQueue();
      expect(locked.marked, isEmpty);
      locked.controller.dispose();

      final chat = await open();
      chat.controller
        ..toggleSearch()
        ..search('m11')
        ..setAtBottom(true);
      await pumpEventQueue();
      expect(chat.marked, isEmpty);
      chat.controller.dispose();
    });

    test('chat_read_marker_changed from another session clears the '
        'count', () async {
      final chat = await open();

      chat.events.add(
        const FileEvent(
          kind: 'chat_read_marker_changed',
          path: '',
          data: {'channelId': 2, 'lastReadMessageId': 30, 'unreadCount': 0},
        ),
      );
      await pumpEventQueue();

      expect(unreadOf(chat, '2'), 0);
      expect(unreadOf(chat, '1'), 2);
      chat.controller.dispose();
    });

    test('a message from someone else in another channel adds one', () async {
      final chat = await open();

      chat.events.add(
        const FileEvent(
          kind: 'chat_message_created',
          path: '',
          data: {
            'channelId': 2,
            'messageId': 31,
            'message': {'id': 31, 'channelId': 2, 'authorId': 8},
          },
        ),
      );
      await pumpEventQueue();

      expect(unreadOf(chat, '2'), 6);
      chat.controller.dispose();
    });
  });

  // #3157: a mention in a channel that was never opened shows on its row.
  test('a channel item carries its unread mentions', () async {
    final chat = FakeChat(
      channels: [
        ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 2,
          name: 'random',
          permissions: memberSet,
          unreadCount: 2,
        ),
      ],
    );
    ChatMessage unread(int id, String text) => ChatMessage(
      id: id,
      channelId: 2,
      authorId: 8,
      keyVersion: 1,
      ciphertext: utf8.encode(text),
      createdAt: DateTime.utc(2026, 9, 25, 10, id),
    );
    chat.unreadMessages[2] = [unread(30, 'hi @ada'), unread(31, 'anyone?')];
    chat.controller.select('general');
    await chat.controller.refresh();
    await pumpEventQueue();

    final items = chat.controller.channelItems;
    expect(items.firstWhere((c) => c.id == '2').mentionCount, 1);
    expect(items.firstWhere((c) => c.id == '1').mentionCount, 0);
    expect(chat.opened.keys, [1], reason: 'random was never opened');
    chat.controller.dispose();
  });

  // #4675: each row shows its newest message, opened on this device, and
  // when it was posted; one with no message shows neither.
  test('a channel item carries its newest message and time', () async {
    final sent = DateTime.utc(2026, 9, 25, 10, 31);
    final chat = FakeChat(
      channels: [
        ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 2,
          name: 'random',
          permissions: memberSet,
          lastMessageId: 31,
          lastMessageAt: sent,
        ),
      ],
    );
    chat.unreadMessages[2] = [
      ChatMessage(
        id: 31,
        channelId: 2,
        authorId: 8,
        keyVersion: 1,
        ciphertext: utf8.encode('**anyone** around?'),
        createdAt: sent,
      ),
    ];
    chat.controller.select('general');
    await chat.controller.refresh();
    await pumpEventQueue();

    final items = chat.controller.channelItems;
    final random = items.firstWhere((c) => c.id == '2');
    expect(random.preview, 'anyone around?');
    expect(random.lastActivity, sent.toLocal());
    final general = items.firstWhere((c) => c.id == '1');
    expect(general.preview, isNull);
    expect(general.lastActivity, isNull);
    chat.controller.dispose();
  });

  group('on-device search (#2429)', () {
    Future<FakeChat> openGeneral() async {
      final chat = FakeChat();
      chat.controller.select('general');
      await chat.controller.refresh();
      chat.opened[1]!.fakeEntries = [
        ChatTimelineSystem(
          event: event(ChatChannelEvent.keyCreated, {'version': 1}),
          isVerified: true,
        ),
        ChatTimelineMessage(
          message: message(1),
          state: ChatMessageState.ready,
          text: 'Lunch at noon?',
        ),
        ChatTimelineMessage(
          message: message(2, author: 9),
          state: ChatMessageState.waiting,
        ),
        ChatTimelineMessage(
          message: message(3),
          state: ChatMessageState.unreadable,
        ),
        ChatTimelineMessage(
          message: message(4),
          state: ChatMessageState.deleted,
        ),
        ChatTimelineMessage(
          message: message(5),
          state: ChatMessageState.ready,
          text: 'Bring the lunch boxes',
        ),
        ChatTimelineMessage(
          message: message(6),
          state: ChatMessageState.ready,
          text: 'See you there',
        ),
      ];
      return chat;
    }

    test('finds a loaded message whatever its case, newest first', () async {
      final chat = await openGeneral();
      final c = chat.controller;
      expect(c.canSearch, isTrue);

      c
        ..toggleSearch()
        ..search('  LUNCH ');

      expect(c.isSearching, isTrue);
      expect(c.searchMatchCount, 2);
      expect(c.messageItems.map((i) => i.id), ['5', '1']);
      c.dispose();
    });

    test('searches only text it has decrypted, and no pending send', () async {
      final chat = await openGeneral();
      final c = chat.controller;
      final sending = Completer<void>();
      chat.opened[1]!.onSend = (_) => sending.future;
      unawaited(c.send('lunch is pending'));
      expect(c.outboundSends.single.text, 'lunch is pending');
      expect(
        c.messageItems.map((item) => item.body),
        isNot(contains('lunch is pending')),
      );

      c
        ..toggleSearch()
        // Every row that isn't ready text: the system line's sentence, the
        // waiting author's name and the unreadable and deleted bodies.
        ..search('e');

      expect(c.messageItems.map((i) => i.kind).toSet(), {ChatMessageKind.text});
      expect(c.messageItems.map((i) => i.id), ['6', '5']);
      sending.complete();
      await pumpEventQueue();
      c.dispose();
    });

    test('a blank query shows the whole timeline and counts nothing', () async {
      final chat = await openGeneral();
      final c = chat.controller;
      final all = c.messageItems.length;

      expect(c.searchMatchCount, isNull);
      c.toggleSearch();
      expect(c.searchMatchCount, isNull);
      expect(c.messageItems, hasLength(all));
      c.search('   ');
      expect(c.searchMatchCount, isNull);
      expect(c.messageItems, hasLength(all));

      c.search('nothing says this');
      expect(c.searchMatchCount, 0);
      expect(c.messageItems, isEmpty);
      c.dispose();
    });

    // cspell:words strasse straße straẞe résumé
    test('folds accents and ß so a plain query finds them', () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.fakeEntries = [
        ChatTimelineMessage(
          message: message(1),
          state: ChatMessageState.ready,
          text: 'Café at the Straße',
        ),
        ChatTimelineMessage(
          message: message(2),
          state: ChatMessageState.ready,
          text: 'NAÏVE RÉSUMÉ',
        ),
        ChatTimelineMessage(
          message: message(3),
          state: ChatMessageState.ready,
          text: 'plain cafe',
        ),
      ];
      c.toggleSearch();

      c.search('cafe');
      expect(c.messageItems.map((i) => i.id), ['3', '1']);
      c.search('CAFÉ');
      expect(c.messageItems.map((i) => i.id), ['3', '1']);
      c.search('strasse');
      expect(c.messageItems.map((i) => i.id), ['1']);
      c.search('STRAẞE');
      expect(c.messageItems.map((i) => i.id), ['1']);
      c.search('naive resume');
      expect(c.messageItems.map((i) => i.id), ['2']);
      c.search('résumé');
      expect(c.messageItems.map((i) => i.id), ['2']);
      c.dispose();
    });

    test('matches the text a reader sees, not its Markdown (#4408)', () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.fakeEntries = [
        ChatTimelineMessage(
          message: message(1),
          state: ChatMessageState.ready,
          text: '**lunch** at _noon_',
        ),
        ChatTimelineMessage(
          message: message(2),
          state: ChatMessageState.ready,
          text: 'see [the menu](https://example.com/menu)',
        ),
      ];
      c.toggleSearch();

      c.search('lunch at noon');
      expect(c.messageItems.map((i) => i.id), ['1']);
      c.search('the menu');
      expect(c.messageItems.map((i) => i.id), ['2']);
      // The markup and a link's address are not what a reader sees.
      c.search('**');
      expect(c.searchMatchCount, 0);
      c.search('example.com');
      expect(c.searchMatchCount, 0);
      c.dispose();
    });

    test(
      'a resync keeps the search and matches the messages fetched again',
      () async {
        final chat = await openGeneral();
        final c = chat.controller
          ..toggleSearch()
          ..search('lunch');
        expect(c.searchMatchCount, 2);

        chat.opened[1]!.fakeEntries = [
          ChatTimelineMessage(
            message: message(7),
            state: ChatMessageState.ready,
            text: 'Second lunch',
          ),
        ];
        chat.events.add(const FileEvent(kind: 'resync', path: ''));
        await pumpEventQueue();

        expect(c.isSearching, isTrue);
        expect(c.messageItems.map((i) => i.id), ['7']);
        c.dispose();
      },
    );

    test('closing search forgets the query', () async {
      final chat = await openGeneral();
      final c = chat.controller
        ..toggleSearch()
        ..search('lunch')
        ..toggleSearch();

      expect(c.isSearching, isFalse);
      expect(c.searchMatchCount, isNull);
      c.dispose();
    });

    test('switching channels drops the search and its query', () async {
      final chat = await openGeneral();
      final c = chat.controller
        ..toggleSearch()
        ..search('lunch')
        ..select('2');

      expect(c.selectedChannel?.id, 2);
      expect(c.isSearching, isFalse);
      c.dispose();
    });

    test('a channel you left is no longer searched', () async {
      final chat = FakeChat();
      final c = chat.controller..select('2');
      await c.refresh();
      final random = chat.opened[2]!
        ..fakeEntries = [
          ChatTimelineMessage(
            message: message(1),
            state: ChatMessageState.ready,
            text: 'the secret plan',
          ),
        ];
      c
        ..toggleSearch()
        ..search('secret');
      expect(c.searchMatchCount, 1);

      expect(await c.leaveChannel(), isTrue);

      expect(random.disposed, isTrue);
      expect(c.selectedChannel?.id, 1);
      expect(c.isSearching, isFalse);
      c
        ..toggleSearch()
        ..search('secret');
      expect(c.searchMatchCount, 0);
      expect(c.messageItems, isEmpty);
      c.dispose();
    });

    test('searching asks the Quark for nothing', () async {
      final chat = await openGeneral();
      final c = chat.controller;
      final calls = [...chat.calls];
      final memberLoads = chat.memberLoads;

      c
        ..toggleSearch()
        ..search('lunch');
      expect(c.messageItems, hasLength(2));
      c.toggleSearch();
      await pumpEventQueue();

      expect(chat.calls, calls);
      expect(chat.memberLoads, memberLoads);
      expect(chat.opened[1]!.opens, 1);
      expect(chat.opened[1]!.sent, isEmpty);
      c.dispose();
    });

    test('locking drops the search and its query', () async {
      final chat = await openGeneral();
      final c = chat.controller
        ..toggleSearch()
        ..search('lunch');

      chat.unlocked = false;
      chat.keys.notifyListeners();

      expect(c.canSearch, isFalse);
      expect(c.isSearching, isFalse);
      c.toggleSearch();
      expect(c.isSearching, isFalse);
      c.dispose();
    });

    test('there is nothing to search while locked or without a timeline', () {
      final locked = FakeChat(unlocked: false);
      locked.controller.select('general');
      expect(locked.controller.canSearch, isFalse);
      locked.controller.dispose();

      final none = FakeChat();
      expect(none.controller.canSearch, isFalse);
      none.controller.dispose();
    });

    test('search matches edited text and drops the old text (#3483)', () async {
      final chat = await openGeneral();
      final c = chat.controller
        ..toggleSearch()
        ..search('lunch');
      expect(c.messageItems.map((i) => i.id), ['5', '1']);

      chat.opened[1]!.setEntries([
        for (final e in chat.opened[1]!.fakeEntries)
          if (e is ChatTimelineMessage && e.message.id == 1)
            ChatTimelineMessage(
              message: ChatMessage(
                id: 1,
                channelId: 1,
                authorId: 7,
                keyVersion: 1,
                ciphertext: null,
                createdAt: e.message.createdAt,
                editedAt: DateTime.utc(2026, 9, 25, 11),
              ),
              state: ChatMessageState.ready,
              text: 'Dinner at seven',
            )
          else
            e,
      ]);

      expect(c.messageItems.map((i) => i.id), ['5']);
      c.search('dinner');
      expect(c.messageItems.map((i) => i.id), ['1']);
      c.dispose();
    });

    test('search matches attachment captions and does not match attachment '
        'filenames (#3480)', () async {
      final chat = await openGeneral();
      final c = chat.controller;
      chat.opened[1]!.setEntries([
        ChatTimelineMessage(
          message: message(1),
          state: ChatMessageState.ready,
          text: 'cabin photo',
          attachments: [
            ChatOpenAttachment(
              id: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
              name: 'secret-filename.pdf',
              mime: 'application/pdf',
              size: 12,
              key: Uint8List(32),
              nonce: Uint8List(16),
            ),
          ],
        ),
      ]);
      c.toggleSearch();

      c.search('cabin');
      expect(c.messageItems.map((i) => i.id), ['1']);
      c.search('secret-filename');
      expect(c.searchMatchCount, 0);
      expect(c.messageItems, isEmpty);
      c.dispose();
    });
  });

  test(
    'typing indicator clears when switching channels or locking chat (#3483)',
    () async {
      final chat = FakeChat(
        members: [
          ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
          const ChatMember(
            userId: 8,
            name: 'bob',
            permissions: {ChatPermission.readMessages},
          ),
        ],
      );
      final c = chat.controller..select('general');
      await c.refresh();

      chat.opened[1]!.fakeTyping = {8};
      chat.opened[1]!.notifyListeners();
      expect(c.typingNames, ['bob']);

      c.select('2');
      await pumpEventQueue();
      expect(c.typingNames, isEmpty);

      c.select('1');
      await pumpEventQueue();
      expect(c.typingNames, isEmpty);

      chat.opened[1]!.fakeTyping = {8};
      chat.opened[1]!.notifyListeners();
      expect(c.typingNames, ['bob']);

      chat.unlocked = false;
      chat.keys.notifyListeners();
      expect(c.typingNames, isEmpty);

      chat.unlocked = true;
      chat.keys.notifyListeners();
      c.select(null);
      expect(c.typingNames, isEmpty);
      c.dispose();
    },
  );

  // #2623: a mention resolves against the accounts that read the channel.
  test('mentions resolve to the readers, alone or through a group', () async {
    final chat = FakeChat(
      members: [
        const ChatMember(
          groupId: 4,
          name: 'family',
          permissions: memberSet,
          users: [
            ChatMemberUser(id: 9, username: 'bob'),
            ChatMemberUser(id: 7, username: 'ada'),
          ],
        ),
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        const ChatMember(userId: 10, name: 'Carol', permissions: memberSet),
        const ChatMember(
          userId: 11,
          name: 'dan',
          permissions: {ChatPermission.manageMembers},
        ),
      ],
    );
    expect(chat.controller.mentionNames, isEmpty);
    expect(chat.controller.currentUserName, isNull);
    chat.controller.select('general');
    await chat.controller.refresh();

    expect(chat.controller.mentionNames, ['ada', 'bob', 'Carol']);
    expect(chat.controller.currentUserName, 'ada');
    chat.controller.dispose();
  });

  // #3894: export goes where it was asked, the Quark copy beside any file
  // of the same name, with the answers this device opened.
  test('exports a poll to a download or the home folder', () async {
    final chat = FakeChat();
    chat.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 5,
          channelId: 1,
          authorId: 7,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25),
          poll: const ChatPoll(),
        ),
        state: ChatMessageState.ready,
        question: const ChatPollQuestion(
          prompt: 'Lunch?',
          options: ['Soup', 'Salad'],
        ),
        pollAnswers: [
          ChatOpenPollAnswer(
            response: ChatPollResponse(
              id: 1,
              messageId: 5,
              userId: 7,
              keyVersion: 1,
              ciphertext: Uint8List(0),
            ),
            answer: const ChatPollAnswer(choices: [1]),
          ),
        ],
      ),
    ];
    chat.controller.select('general');
    await chat.controller.refresh();

    expect(
      await chat.controller.exportPoll(
        '5',
        ChatPollExportFormat.csv,
        ChatPollExportDestination.download,
      ),
      'Lunch.csv',
    );
    expect(chat.exported, 'Name,Lunch?\nada,Salad');

    final home = homePath(AppSettings.instance.username);
    expect(
      await chat.controller.exportPoll(
        '5',
        ChatPollExportFormat.qsheet,
        ChatPollExportDestination.quark,
      ),
      '$home/Lunch.qsheet',
    );
    expect(chat.calls, [
      'download Lunch.csv',
      'upload "$home" Lunch.qsheet keepBoth=true',
    ]);

    expect(
      await chat.controller.exportPoll(
        '6',
        ChatPollExportFormat.json,
        ChatPollExportDestination.download,
      ),
      isNull,
      reason: 'not a loaded poll',
    );
    chat.controller.dispose();
  });

  group('presence (#4636)', () {
    const dm = ChatChannel(
      id: 8,
      name: '',
      kind: ChatChannel.directKind,
      isPrivate: true,
      permissions: memberSet,
      members: [
        ChatMemberUser(id: 7, username: 'ada'),
        ChatMemberUser(id: 9, username: 'bob'),
      ],
    );
    final people = [
      ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
      const ChatMember(userId: 11, name: 'cy', permissions: memberSet),
      const ChatMember(
        groupId: 4,
        name: 'family',
        permissions: memberSet,
        users: [ChatMemberUser(id: 9, username: 'bob')],
      ),
    ];

    test('refresh marks online members and direct messages', () async {
      final chat = FakeChat(channels: [...fakeChannels, dm], members: people)
        ..online = {9};
      chat.controller.select('general');
      await chat.controller.refresh();
      await pumpEventQueue();
      final c = chat.controller;

      expect(c.isOnline(9), isTrue);
      expect(c.memberItems.map((m) => (m.id, m.isOnline)), [
        ('7', false),
        ('11', false),
        ('group_4', false),
      ]);
      expect(c.memberItems.last.members.single.isOnline, isTrue);
      expect(c.directMessageItems.single.isOnline, isTrue);
      c.dispose();
    });

    test('chat_presence_changed moves the dot without a fetch', () async {
      final chat = FakeChat(channels: [...fakeChannels, dm], members: people);
      chat.controller.select('general');
      await chat.controller.refresh();
      await pumpEventQueue();
      final c = chat.controller;
      final fetches = chat.presenceFetches;

      chat.events.add(
        const FileEvent(
          kind: 'chat_presence_changed',
          path: '',
          data: {'userId': 11, 'online': true},
        ),
      );
      await pumpEventQueue();
      expect(c.memberItems[1].isOnline, isTrue);

      chat.events.add(
        const FileEvent(
          kind: 'chat_presence_changed',
          path: '',
          data: {'userId': 11, 'online': false},
        ),
      );
      await pumpEventQueue();
      expect(c.memberItems[1].isOnline, isFalse);
      expect(
        chat.presenceFetches,
        fetches,
        reason: 'the event carries the change',
      );
      c.dispose();
    });

    test('a reconnect and a channel change fetch presence again', () async {
      final chat = FakeChat(members: people);
      chat.controller.select('general');
      await chat.controller.refresh();
      await pumpEventQueue();
      expect(chat.controller.isOnline(11), isFalse);

      chat.online = {11};
      chat.events.add(const FileEvent(kind: 'resync', path: ''));
      await pumpEventQueue();
      expect(chat.controller.isOnline(11), isTrue);

      chat.online = {};
      chat.events.add(
        const FileEvent(
          kind: 'chat_channel_changed',
          path: '',
          data: {'channelId': 2},
        ),
      );
      await pumpEventQueue();
      expect(chat.controller.isOnline(11), isFalse);
      chat.controller.dispose();
    });

    test('an anonymous channel shows no one online', () async {
      const whispers = ChatChannel(
        id: 5,
        name: 'whispers',
        anonymous: true,
        selfId: -70,
        permissions: memberSet,
      );
      final chat = FakeChat(
        channels: [...fakeChannels, whispers],
        members: const [
          ChatMember(userId: 9, name: 'Fox', permissions: memberSet),
        ],
      )..online = {9};
      chat.controller.select('5');
      await chat.controller.refresh();
      await pumpEventQueue();

      expect(chat.controller.isOnline(9), isTrue);
      expect(chat.controller.memberItems.single.isOnline, isFalse);
      chat.controller.dispose();
    });
  });

  group('anonymous channels (#2949)', () {
    const whispers = ChatChannel(
      id: 5,
      name: 'whispers',
      anonymous: true,
      selfId: -70,
      permissions: memberSet,
    );

    test('the channel list goes to the keys controller', () async {
      // It publishes this account's keys for every anonymous channel in it,
      // so a holder can grant the key before the channel is opened.
      final chat = FakeChat(channels: [...fakeChannels, whispers]);

      await chat.controller.refresh();

      expect(chat.remembered?.map((c) => c.id), [1, 2, 5]);
    });

    test('a member sees aliases and is known by its pseudonym', () async {
      final chat = FakeChat(
        channels: [...fakeChannels, whispers],
        members: const [
          ChatMember(
            userId: -70,
            name: 'Anonymous 1',
            pseudonymId: -70,
            alias: 'Anonymous 1',
            permissions: memberSet,
          ),
          ChatMember(
            userId: -80,
            name: 'Fox',
            pseudonymId: -80,
            alias: 'Fox',
            permissions: {...memberSet, ChatPermission.mentionEveryone},
          ),
        ],
      );
      chat.entries[5] = [
        ChatTimelineMessage(
          message: message(1, author: -80),
          state: ChatMessageState.ready,
          text: 'hi @Anonymous 1',
        ),
        ChatTimelineMessage(
          message: message(2, author: -70),
          state: ChatMessageState.ready,
          text: 'hello',
        ),
      ];
      chat.controller.select('5');
      await chat.controller.refresh();
      final c = chat.controller;

      expect(c.isSelectedAnonymous, isTrue);
      expect(c.currentUserKey, '-70');
      expect(c.currentUserName, 'Anonymous 1');
      expect(c.mentionNames, ['Anonymous 1', 'Fox']);
      expect(c.mentionEveryoneAuthorIds, {'-80'});
      expect(c.nameOf(-80), 'Fox');
      expect(
        c.avatarVersionOf(-80),
        isNull,
        reason: 'no picture is fetched for a pseudonym',
      );
      expect(c.messageItems.map((i) => (i.authorId, i.authorName)), [
        ('-70', 'Anonymous 1'),
        ('-80', 'Fox'),
      ]);
      expect(c.memberItems.map((i) => i.accountName), [null, null]);
      expect(c.canLeaveSelected, isTrue);
      expect(c.canMessageMembers, isFalse);
      expect(c.canEditAliases, isTrue, reason: 'everyone renames themselves');

      await c.leaveChannel();
      expect(chat.calls, [
        'remove 5 user=7 group=null',
        'sign 42 user=-70 null',
      ], reason: 'the leave event names the pseudonym');
      c.dispose();
    });

    test('a member resolves everyone from the account rows the Quark '
        'sends in place of group users', () async {
      // The exact shape `GET .../members` gives a viewer without
      // manage_members: groups without `users`, then one account row per
      // person carrying its effective set.
      final json =
          jsonDecode('''
{"members":[
  {"groupId":1,"name":"everyone","builtin":true,"permissions":["read_messages"]},
  {"userId":-7719917998658680,"name":"Anonymous 3628","builtin":false,
   "permissions":["read_messages","send_messages"],
   "pseudonymId":-7719917998658680,"alias":"Anonymous 3628"}
]}''')
              as Map<String, dynamic>;
      const self = -7719917998658680;
      final chat = FakeChat(
        channels: [
          ...fakeChannels,
          const ChatChannel(
            id: 5,
            name: 'whispers',
            anonymous: true,
            selfId: self,
            permissions: memberSet,
          ),
        ],
        members: [
          for (final m in json['members'] as List)
            ChatMember.fromJson(m as Map<String, dynamic>),
        ],
      );
      chat.controller.select('5');
      await chat.controller.refresh();
      final c = chat.controller;

      expect(
        c.memberItems.map((i) => (i.id, i.name, i.isGroup, i.members.length)),
        [
          ('group_1', 'everyone', true, 0),
          ('$self', 'Anonymous 3628', false, 0),
        ],
      );
      expect(c.memberItems.last.accountName, isNull);
      expect(c.mentionNames, ['Anonymous 3628'], reason: 'counted once');
      expect(c.members.userIdsHolding(ChatPermission.readMessages), {self});
      expect(c.members.userIdsHolding(ChatPermission.sendMessages), {
        self,
      }, reason: 'the account row carries the effective set');
      expect(c.currentUserName, 'Anonymous 3628');
      expect(c.nameOf(self), 'Anonymous 3628');
      expect(c.aliasOf('$self'), 'Anonymous 3628');
      expect(
        c.canManageMembers,
        isFalse,
        reason: 'the member list offers no remove on any row',
      );
      expect(
        c.canEditAliases,
        isTrue,
        reason: 'a member renames themselves, the list offering only their row',
      );
      expect(c.currentUserKey, '$self', reason: 'the row the list offers');
      expect(await c.setAlias('$self', 'Wren'), isTrue);
      expect(chat.calls.last, 'alias 5 user=$self "Wren"');
      c.dispose();
    });

    test('a manager sees who is who and renames an alias', () async {
      final chat = FakeChat(
        channels: [
          ...fakeChannels,
          ChatChannel(
            id: 5,
            name: 'whispers',
            anonymous: true,
            selfId: -70,
            permissions: ownerSet,
          ),
        ],
        members: [
          ChatMember(
            userId: 7,
            name: 'ada',
            pseudonymId: -70,
            alias: 'Anonymous 1',
            avatarUpdatedAt: 3,
            permissions: ownerSet,
          ),
          const ChatMember(
            userId: 8,
            name: 'bob',
            pseudonymId: -80,
            alias: 'Fox',
            avatarUpdatedAt: 5,
            permissions: memberSet,
          ),
        ],
      );
      chat.controller.select('5');
      await chat.controller.refresh();
      final c = chat.controller;

      expect(c.memberItems.map((i) => (i.id, i.name, i.accountName)), [
        ('7', 'Anonymous 1', 'ada'),
        ('8', 'Fox', 'bob'),
      ]);
      expect(c.nameOf(-80), 'Fox');
      expect(c.nameOf(8), 'Fox');
      expect(c.avatarVersionOf(-80), isNull);
      expect(c.avatarVersionOf(8), isNull);
      expect(c.currentUserName, 'Anonymous 1');
      expect(c.canEditAliases, isTrue);
      expect(c.aliasOf('8'), 'Fox');

      expect(await c.setAlias('8', 'Wolf'), isTrue);
      chat.failWith = const ApiException(409);
      expect(await c.setAlias('8', 'Anonymous 1'), isFalse);
      expect(
        Errors.chatAlias(c.saveError, 'change the alias'),
        Errors.chatAliasTaken,
      );

      expect(await c.removeMember('8'), isNull);
      expect(chat.calls, [
        'alias 5 user=8 "Wolf"',
        'alias 5 user=8 "Anonymous 1"',
        'remove 5 user=8 group=null',
        'sign 42 user=-80 null',
      ]);
      c.dispose();
    });

    test('a new channel can be made anonymous', () async {
      final chat = FakeChat();
      await chat.controller.refresh();

      final created = await chat.controller.createChannel(
        'whispers',
        '',
        anonymous: true,
      );

      expect(created?.anonymous, isTrue);
      expect(chat.calls, ['create whispers "" anonymous', 'ensure keys 12']);
      chat.controller.dispose();
    });
  });

  group('side conversations (#4348)', () {
    ChatTimelineMessage entry(
      int id,
      String text, {
      int author = 7,
      int? rootId,
    }) => ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: 1,
        authorId: author,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10, id),
        rootId: rootId,
      ),
      state: ChatMessageState.ready,
      text: text,
    );

    Future<FakeChat> open({String? branch = '5'}) async {
      final chat = FakeChat();
      chat.entries[1] = [entry(5, 'the sink')];
      chat.roots[5] = entry(5, 'the sink');
      chat.replies[5] = [entry(6, 'on it', author: 8, rootId: 5)];
      chat.controller.select('1', branchId: branch);
      await chat.controller.refresh();
      await pumpEventQueue();
      return chat;
    }

    test('the URL opens the side conversation beside its channel', () async {
      final chat = await open();
      final c = chat.controller;

      expect(c.isBranchOpen, isTrue);
      expect(c.branchId, '5');
      expect(chat.branches[5]!.rootId, 5);
      expect(chat.branches[5]!.opens, 1);
      expect(c.branchParent?.body, 'the sink');
      expect(c.branchItems.map((m) => m.body), ['on it']);
      // The channel's timeline is its own.
      expect(c.messageItems.map((m) => m.body), ['the sink']);
      c.dispose();
      expect(chat.branches[5]!.disposed, isTrue);
    });

    test('an id that is no readable parent opens the channel alone', () async {
      for (final id in ['99', 'nope']) {
        final chat = await open(branch: id);
        final c = chat.controller;
        expect(c.selectedChannel?.id, 1, reason: id);
        expect(c.isBranchOpen, isFalse, reason: id);
        expect(c.branchId, isNull, reason: id);
        expect(chat.branches[99]?.disposed ?? true, isTrue, reason: id);
        c.dispose();
      }
    });

    test('a reply goes through the pending sends to the side conversation, '
        'not the channel', () async {
      final chat = await open();
      final c = chat.controller;
      final branch = chat.branches[5]!;
      final reply = Completer<void>();
      branch.onSend = (_) => reply.future;

      final sending = c.sendInBranch('plumber at 3');
      expect(c.branchOutboundSends.map((p) => p.text), ['plumber at 3']);
      expect(c.branchOutboundSends.single.rootId, 5);
      expect(c.branchOutboundSends.single.clientMessageId, isNotEmpty);
      expect(c.outboundSends, isEmpty);
      reply.complete();
      await sending;

      expect(branch.sent, ['plumber at 3']);
      expect(chat.opened[1]!.sent, isEmpty);
      expect(c.branchOutboundSends, isEmpty);
      c.dispose();
    });

    test('a failed reply waits for retry or discard there', () async {
      final chat = await open();
      final c = chat.controller;
      final branch = chat.branches[5]!;
      branch.onSend = (_) async => throw Exception('offline');

      await c.sendInBranch('plumber at 3');
      final failed = c.branchOutboundSends.single;
      expect(failed.failed, isTrue);

      branch.onSend = null;
      await c.retry(failed.id);
      expect(branch.sentClientIds, [
        failed.clientMessageId,
        failed.clientMessageId,
      ]);
      expect(c.branchOutboundSends, isEmpty);
      c.dispose();
    });

    test('also to channel posts the reply, then a channel message quoting '
        'the parent (#4350)', () async {
      final chat = await open();
      final c = chat.controller;
      final branch = chat.branches[5]!;
      final channel = chat.opened[1]!;

      c.setBranchAlsoToChannel(true);
      await c.sendInBranch('plumber booked for Tuesday');

      expect(branch.sent, ['plumber booked for Tuesday']);
      expect(channel.sent, ['plumber booked for Tuesday']);
      expect(channel.sentReplyTo, [5]);
      expect(channel.sentClientIds.single, isNot(branch.sentClientIds.single));
      expect(c.branchAlsoToChannel, isFalse, reason: 'reset after a send');
      expect(c.outboundSends, isEmpty);
      expect(c.branchOutboundSends, isEmpty);

      await c.sendInBranch('thanks');
      expect(channel.sent, hasLength(1), reason: 'off again by default');
      c.dispose();
    });

    test('a failed channel copy waits alone for retry; the reply is not '
        'sent twice (#4350)', () async {
      final chat = await open();
      final c = chat.controller;
      final branch = chat.branches[5]!;
      final channel = chat.opened[1]!;
      channel.onSend = (_) async => throw Exception('offline');

      c.setBranchAlsoToChannel(true);
      await c.sendInBranch('plumber booked');

      expect(branch.sent, ['plumber booked']);
      expect(c.branchOutboundSends, isEmpty);
      final failed = c.outboundSends.single;
      expect(failed.failed, isTrue);
      expect(failed.replyTo, 5);

      channel.onSend = null;
      await c.retry(failed.id);
      expect(branch.sent, ['plumber booked']);
      expect(channel.sentClientIds, [
        failed.clientMessageId,
        failed.clientMessageId,
      ]);
      expect(c.outboundSends, isEmpty);
      c.dispose();
    });

    test(
      'a failed reply keeps its channel copy for the retry (#4350)',
      () async {
        final chat = await open();
        final c = chat.controller;
        final branch = chat.branches[5]!;
        final channel = chat.opened[1]!;
        branch.onSend = (_) async => throw Exception('offline');

        c.setBranchAlsoToChannel(true);
        await c.sendInBranch('plumber booked');
        expect(channel.sent, isEmpty);

        branch.onSend = null;
        await c.retry(c.branchOutboundSends.single.id);
        expect(channel.sent, ['plumber booked']);
        expect(channel.sentReplyTo, [5]);
        c.dispose();
      },
    );

    test(
      'edit, delete and react reach the reply in the side conversation',
      () async {
        final chat = await open();
        final c = chat.controller;
        chat.branches[5]!.setEntries([entry(6, 'on it', rootId: 5)]);

        c.startEdit('6');
        expect(c.editingMessageId, '6');
        expect(c.isEditingInBranch, isTrue);
        expect(await c.submitEdit('on it now'), isNull);
        expect(await c.deleteMessage('6'), isNull);
        expect(await c.toggleReaction('6', '👍'), isNull);
        // The channel's own message still goes to the channel.
        expect(await c.deleteMessage('5'), isNull);

        expect(chat.branches[5]!.edited, ['6 on it now']);
        expect(chat.branches[5]!.deleted, [6]);
        expect(chat.branches[5]!.reacted, ['6 👍']);
        expect(chat.opened[1]!.deleted, [5]);
        c.dispose();
      },
    );

    test('closing it, or changing the channel, disposes it', () async {
      final chat = await open();
      final c = chat.controller;
      final first = chat.branches[5]!;

      c.select('1');
      expect(c.isBranchOpen, isFalse);
      expect(first.disposed, isTrue);

      c.select('1', branchId: '5');
      await pumpEventQueue();
      final second = chat.branches[5]!;
      expect(c.isBranchOpen, isTrue);
      c.select('2', branchId: '5');
      await pumpEventQueue();
      expect(second.disposed, isTrue);
      c.dispose();
    });

    test('the side conversation in view at its newest reply is marked read '
        '(#4349)', () async {
      final chat = await open();
      final c = chat.controller;
      expect(chat.marked, isEmpty, reason: 'nothing is in view yet');

      c.setBranchAtBottom(true);
      c.setBranchAtBottom(true);
      await pumpEventQueue();
      expect(chat.marked, ['branch 5 6']);

      c.setBranchAtBottom(false);
      chat.branches[5]!.fakeEntries = [
        ...chat.branches[5]!.fakeEntries,
        entry(7, 'there soon', author: 8, rootId: 5),
      ];
      chat.branches[5]!.notifyListeners();
      await pumpEventQueue();
      expect(chat.marked, ['branch 5 6'], reason: 'scrolled away');
      c.setBranchAtBottom(true);
      await pumpEventQueue();
      expect(chat.marked, ['branch 5 6', 'branch 5 7']);
      c.dispose();
    });

    test('a chip is unread for a branch this account is in, or one that '
        'mentions it (#4349)', () async {
      ChatTimelineMessage root(int id, ChatBranch branch) =>
          ChatTimelineMessage(
            message: ChatMessage(
              id: id,
              channelId: 1,
              authorId: 8,
              keyVersion: 1,
              ciphertext: null,
              createdAt: DateTime.utc(2026, 9, 25, 10, id),
              branch: branch,
            ),
            state: ChatMessageState.ready,
            text: 'root $id',
          );
      final at = DateTime.utc(2026, 9, 25, 11);
      final chat = FakeChat(
        channels: [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
            branchUnreadCount: 1,
            otherBranchUnreadCount: 2,
          ),
          ChatChannel(
            id: 2,
            name: 'random',
            permissions: memberSet,
            branchUnreadCount: 1,
            otherBranchUnreadCount: 1,
          ),
        ],
      );
      chat.entries[1] = [
        root(
          5,
          ChatBranch(
            replyCount: 1,
            lastReplyAt: at,
            unreadCount: 1,
            involved: true,
          ),
        ),
        root(6, ChatBranch(replyCount: 1, lastReplyAt: at, unreadCount: 1)),
        root(7, ChatBranch(replyCount: 1, lastReplyAt: at, unreadCount: 1)),
        root(8, ChatBranch(replyCount: 1, lastReplyAt: at, involved: true)),
      ];
      ChatMessage reply(int id, int rootId, String text) => ChatMessage(
        id: id,
        channelId: 1,
        authorId: 8,
        keyVersion: 1,
        ciphertext: utf8.encode(text),
        createdAt: at,
        rootId: rootId,
      );
      chat.unreadMessages[1] = [
        for (final e in chat.entries[1]!.cast<ChatTimelineMessage>()) e.message,
      ];
      chat.unreadReplies[7] = [reply(70, 7, 'hey @ada')];
      // Channel 2: one involved reply and one other that mentions ada.
      chat.unreadMessages[2] = [
        ChatMessage(
          id: 20,
          channelId: 2,
          authorId: 8,
          keyVersion: 1,
          ciphertext: utf8.encode('root'),
          createdAt: at,
          branch: ChatBranch(replyCount: 1, lastReplyAt: at, unreadCount: 1),
        ),
      ];
      chat.unreadReplies[20] = [reply(21, 20, '@ada look')];
      chat.controller.select('general');
      await chat.controller.refresh();
      await pumpEventQueue();

      bool? unreadChip(String id) => chat.controller.messageItems
          .firstWhere((m) => m.id == id)
          .branch
          ?.hasUnread;
      expect(unreadChip('5'), isTrue, reason: 'involved');
      expect(unreadChip('6'), isFalse, reason: 'not involved, no mention');
      expect(unreadChip('7'), isTrue, reason: 'mentions ada');
      expect(unreadChip('8'), isFalse, reason: 'involved, all read');

      final random = chat.controller.channelItems.firstWhere(
        (c) => c.id == '2',
      );
      expect(random.unreadCount, 2, reason: 'involved, plus the mention');
      expect(random.mentionCount, 1);
      chat.controller.dispose();
    });

    test('refreshing catches the side conversation up too', () async {
      final chat = await open();
      final branch = chat.branches[5]!;
      final before = branch.catchUps;
      await chat.controller.refresh();
      expect(branch.catchUps, before + 1);
      chat.controller.dispose();
    });

    test('in an anonymous channel the reply and its root are marked by '
        'the pseudonym (#2949)', () async {
      final chat = FakeChat(
        channels: [
          ...fakeChannels,
          const ChatChannel(
            id: 5,
            name: 'whispers',
            anonymous: true,
            selfId: -70,
            permissions: memberSet,
          ),
        ],
        members: const [
          ChatMember(
            userId: -70,
            name: 'Anonymous 1',
            pseudonymId: -70,
            alias: 'Anonymous 1',
            permissions: memberSet,
          ),
        ],
      );
      ChatOpenReaction mine(int messageId) => ChatOpenReaction(
        reaction: ChatReaction(
          id: messageId,
          messageId: messageId,
          userId: -70,
          keyVersion: 1,
          ciphertext: Uint8List(0),
          createdAt: DateTime.utc(2026, 9, 25),
        ),
        emoji: '👍',
      );
      final root = ChatTimelineMessage(
        message: ChatMessage(
          id: 5,
          channelId: 5,
          authorId: -70,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10, 5),
        ),
        state: ChatMessageState.ready,
        text: 'the sink',
        reactions: [mine(5)],
      );
      chat.roots[5] = root;
      chat.replies[5] = [
        ChatTimelineMessage(
          message: ChatMessage(
            id: 6,
            channelId: 5,
            authorId: -70,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10, 6),
            rootId: 5,
          ),
          state: ChatMessageState.ready,
          text: 'on it',
          reactions: [mine(6)],
        ),
      ];
      chat.controller.select('5', branchId: '5');
      await chat.controller.refresh();
      await pumpEventQueue();
      final c = chat.controller;

      expect(c.branchParent?.reactions.single.reactedByMe, isTrue);
      expect(c.branchItems.single.authorName, 'Anonymous 1');
      expect(c.branchItems.single.reactions.single.reactedByMe, isTrue);
      c.dispose();
    });

    test('works in a direct message', () async {
      final chat = FakeChat(
        channels: [
          ...fakeChannels,
          ChatChannel(
            id: 3,
            name: '',
            isPrivate: true,
            kind: ChatChannel.directKind,
            permissions: memberSet,
          ),
        ],
      );
      chat.roots[9] = entry(9, 'hi');
      chat.controller.select('3', branchId: '9');
      await chat.controller.refresh();
      await pumpEventQueue();

      expect(chat.branches[9]!.channelId, 3);
      expect(chat.controller.isBranchOpen, isTrue);
      await chat.controller.sendInBranch('hello');
      expect(chat.branches[9]!.sent, ['hello']);
      chat.controller.dispose();
    });
  });

  // #4434: slow mode holds a member to one post every so often, and the
  // composer counts the wait down from slowModeUntil.
  group('slow mode (#4434)', () {
    // The fake clock is DateTime(2026, 9, 25, 12).
    final now = DateTime(2026, 9, 25, 12);

    test('a post starts the wait', () async {
      final chat = FakeChat(
        channels: [
          const ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
            slowModeSeconds: 30,
          ),
        ],
      );
      chat.controller.select('general');
      await chat.controller.refresh();
      expect(chat.controller.slowModeUntil, isNull);

      await chat.controller.send('hi');
      expect(
        chat.controller.slowModeUntil,
        now.add(const Duration(seconds: 30)),
      );
      chat.controller.dispose();
    });

    test("the Quark's next post time is kept from the list", () async {
      final next = now.add(const Duration(minutes: 2));
      final chat = FakeChat(
        channels: [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
            slowModeSeconds: 300,
            nextPostAt: next,
          ),
        ],
      );
      chat.controller.select('general');
      await chat.controller.refresh();

      expect(chat.controller.slowModeUntil, next);
      chat.controller.dispose();
    });

    test('an exempt account and a past time wait for nothing', () async {
      final chat = FakeChat(
        channels: [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
            slowModeSeconds: 300,
            slowModeExempt: true,
            nextPostAt: now.add(const Duration(minutes: 2)),
          ),
          ChatChannel(
            id: 2,
            name: 'random',
            permissions: memberSet,
            slowModeSeconds: 300,
            nextPostAt: now.subtract(const Duration(seconds: 1)),
          ),
        ],
      );
      chat.controller.select('general');
      await chat.controller.refresh();
      await chat.controller.send('hi');
      expect(chat.controller.slowModeUntil, isNull);

      chat.controller.select('random');
      await chat.controller.refresh();
      expect(chat.controller.slowModeUntil, isNull);
      chat.controller.dispose();
    });
  });

  // #4638: forwarding sends a copy of a message to any channel or direct
  // message this account may write in.
  group('forwarding (#4638)', () {
    final now = DateTime(2026, 9, 25, 12);
    final photo = ChatOpenAttachment(
      id: 'a' * 64,
      name: 'cabin.png',
      mime: 'image/png',
      size: 4,
      key: Uint8List(32),
      nonce: Uint8List(16),
    );

    FakeChat chatWith() => FakeChat(
      channels: [
        const ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 2,
          name: 'random',
          isPrivate: true,
          permissions: ownerSet,
        ),
        const ChatChannel(
          id: 3,
          name: 'news',
          permissions: {ChatPermission.readMessages},
        ),
        const ChatChannel(
          id: 4,
          name: 'notes',
          permissions: {
            ChatPermission.readMessages,
            ChatPermission.sendMessages,
          },
        ),
        ChatChannel(
          id: 5,
          name: 'slow',
          permissions: memberSet,
          slowModeSeconds: 300,
          nextPostAt: now.add(const Duration(minutes: 5)),
        ),
        const ChatChannel(
          id: 6,
          name: '',
          kind: ChatChannel.directKind,
          isPrivate: true,
          permissions: memberSet,
          members: [
            ChatMemberUser(id: 7, username: 'ada'),
            ChatMemberUser(id: 8, username: 'bob'),
          ],
        ),
      ],
    );

    Future<FakeChat> opened() async {
      final chat = chatWith();
      chat.controller.select('general');
      await chat.controller.refresh();
      chat.opened[1]!.fakeEntries = [
        ChatTimelineMessage(
          message: message(1),
          state: ChatMessageState.ready,
          text: 'plain',
          forwarded: true,
        ),
        ChatTimelineMessage(
          message: message(2),
          state: ChatMessageState.ready,
          text: 'look',
          attachments: [photo],
        ),
        ChatTimelineMessage(
          message: message(3),
          state: ChatMessageState.waiting,
        ),
        ChatTimelineMessage(
          message: message(4),
          state: ChatMessageState.deleted,
        ),
        ChatTimelineMessage(
          message: message(5),
          state: ChatMessageState.unreadable,
        ),
      ];
      return chat;
    }

    test(
      'lists every place it may write in, and attach in for files',
      () async {
        final chat = await opened();
        List<String> names(String id) => [
          for (final d in chat.controller.forwardDestinations(id))
            d.isDirect ? 'dm ${d.name}' : d.name,
        ];

        expect(names('1'), ['general', 'random', 'notes', 'slow', 'dm bob']);
        expect(names('2'), ['general', 'random', 'slow', 'dm bob']);
        for (final id in ['3', '4', '5']) {
          expect(names(id), isEmpty, reason: id);
        }
        expect(chat.controller.forwardWaits.keys, ['5']);
        expect(chat.controller.forwardWaits['5'], contains('12:05'));
        expect(chat.controller.messageItems.last.isForwarded, isTrue);
        chat.controller.dispose();
      },
    );

    test('a copy goes to the channel picked, from this device', () async {
      final chat = await opened();

      expect(await chat.controller.forward('2', '6'), isNull);
      final dm = chat.opened[6]!;
      expect(dm.forwarded, ['look cabin.png']);
      expect(dm.disposed, isTrue, reason: 'a timeline only to post in');

      expect(await chat.controller.forward('1', '1'), isNull);
      expect(chat.opened[1]!.forwarded, ['plain']);
      expect(chat.opened[1]!.disposed, isFalse);
      chat.controller.dispose();
    });

    test('a failure comes back for the dialog to say', () async {
      final chat = await opened();
      chat.opened[1]!.onForward = () async =>
          throw const MessageException('Slow mode is on.');

      final error = await chat.controller.forward('1', '1');

      expect(Errors.message(error, 'forward the message'), 'Slow mode is on.');
      expect(await chat.controller.forward('3', '1'), isA<StateError>());
      chat.controller.dispose();
    });
  });
}
