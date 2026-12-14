import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/chat_unread_mentions_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Unread mentions in channels that are not open (#3157), over a fake Quark
/// whose ciphertext is the message's text. The signed-in account is ada (7).
void main() {
  const read = {ChatPermission.readMessages};
  late ChatUnreadController unread;
  late ChangeNotifier keys;
  late StreamController<FileEvent> events;
  late Map<int, List<ChatMessage>> messages;
  late Map<int, List<ChatMessage>> replies;
  late Set<int> keyless;
  late List<String> calls;
  late bool unlocked;
  Object? failWith;
  var nextId = 1;

  ChatMessage message(
    String text, {
    int channel = 1,
    int author = 8,
    int version = 1,
    bool deleted = false,
    int? rootId,
    ChatBranch? branch,
  }) => ChatMessage(
    id: nextId++,
    channelId: channel,
    authorId: author,
    keyVersion: version,
    ciphertext: deleted ? null : utf8.encode(text),
    createdAt: DateTime.utc(2026, 10, 11),
    deletedAt: deleted ? DateTime.utc(2026, 10, 11) : null,
    rootId: rootId,
    branch: branch,
  );

  ChatUnreadMentionsController build() => ChatUnreadMentionsController(
    unread: unread,
    ensureKeys: (channelId) async {
      calls.add('keys $channelId');
      return false;
    },
    listMembers: (channelId) async => const [
      ChatMember(userId: 7, name: 'ada', permissions: read),
      ChatMember(userId: 8, name: 'bob', permissions: read),
      ChatMember(userId: 9, name: 'ada-marie', permissions: read),
      // cy holds mention_everyone through a group, not a row of her own.
      ChatMember(
        groupId: 3,
        name: 'mods',
        permissions: {
          ChatPermission.readMessages,
          ChatPermission.mentionEveryone,
        },
        users: [ChatMemberUser(id: 10, username: 'cy')],
      ),
    ],
    fetchMessages: (channelId, {limit}) async {
      calls.add('messages $channelId');
      final error = failWith;
      if (error != null) throw error;
      return messages[channelId] ?? const [];
    },
    fetchReplies: (rootId, {limit}) async {
      calls.add('replies $rootId');
      return replies[rootId] ?? const [];
    },
    openMessage: (m) => keyless.contains(m.keyVersion)
        ? null
        : ChatUnreadMentionsController.textOfPlaintext(
            m.ciphertext ?? Uint8List(0),
          ),
    isUnlocked: () => unlocked,
    keyChanges: keys,
    selfIdIn: (_) => 7,
    events: events.stream,
  );

  void setUnread(Map<int, int> counts) => unread.setChannels([
    for (final e in counts.entries)
      ChatChannel(id: e.key, name: 'c${e.key}', unreadCount: e.value),
  ]);

  setUp(() {
    unread = ChatUnreadController(
      listChannels: () async => const [],
      markRead: (channelId, messageId) async => ChatReadMarker(
        channelId: channelId,
        lastReadMessageId: messageId,
        unreadCount: 0,
      ),
      currentUserId: () => 7,
      events: const Stream<FileEvent>.empty(),
    );
    keys = ChangeNotifier();
    events = StreamController<FileEvent>.broadcast();
    messages = {};
    replies = {};
    keyless = {};
    calls = [];
    unlocked = true;
    failWith = null;
  });

  tearDown(() async {
    await events.close();
    unread.dispose();
    keys.dispose();
  });

  test('counts the unread messages that mention the account', () async {
    messages[1] = [
      message('@ada an old one, already read'),
      message('hey @ada'),
      message('@ada mine', author: 7),
      message('@ada gone', deleted: true),
      message('@bob and @ada-marie, not you'),
      message('@Ada again'),
    ];
    final mentions = build();
    var notified = 0;
    mentions.addListener(() => notified++);

    // Three unread: the newest three someone else wrote and nobody deleted.
    setUnread({1: 3, 2: 0});
    await pumpEventQueue();

    expect(mentions.countOf(1), 2);
    expect(mentions.countOf(2), 0);
    expect(notified, 1);
    expect(calls, ['keys 1', 'messages 1'], reason: 'channel 2 has no unread');
    mentions.dispose();
  });

  // #4293: @everyone counts only from an author holding mention_everyone.
  test('counts @everyone from an author allowed to use it', () async {
    messages[1] = [
      message('@everyone from cy', author: 10),
      message('@everyone from bob, who may not', author: 8),
      message('@everyone_else from cy', author: 10),
    ];
    final mentions = build();

    setUnread({1: 3});
    await pumpEventQueue();

    expect(mentions.countOf(1), 1);
    mentions.dispose();
  });

  test('reads a channel again only when its unread count moves', () async {
    messages[1] = [message('hey @ada')];
    final mentions = build();
    setUnread({1: 1});
    await pumpEventQueue();
    setUnread({1: 1});
    keys.notifyListeners();
    await pumpEventQueue();
    expect(calls, ['keys 1', 'messages 1']);

    messages[1] = [...messages[1]!, message('@ada once more')];
    setUnread({1: 2});
    await pumpEventQueue();
    expect(mentions.countOf(1), 2);

    // Read on any device: the count goes with the unread count.
    setUnread({1: 0});
    expect(mentions.countOf(1), 0);
    mentions.dispose();
  });

  test('reads nothing while chat is locked, and reads on unlock', () async {
    messages[1] = [message('hey @ada')];
    unlocked = false;
    final mentions = build();
    setUnread({1: 1});
    await pumpEventQueue();
    expect(calls, isEmpty);
    expect(mentions.countOf(1), 0);

    unlocked = true;
    keys.notifyListeners();
    await pumpEventQueue();
    expect(mentions.countOf(1), 1);

    unlocked = false;
    keys.notifyListeners();
    expect(mentions.countOf(1), 0);
    mentions.dispose();
  });

  test('a message waiting for its key is counted once it opens', () async {
    messages[1] = [message('hey @ada', version: 2), message('hello')];
    keyless = {2};
    final mentions = build();
    setUnread({1: 2});
    await pumpEventQueue();
    expect(mentions.countOf(1), 0);

    // Some other key lands: nothing to read again.
    keys.notifyListeners();
    await pumpEventQueue();
    expect(calls, ['keys 1', 'messages 1']);

    keyless = {};
    keys.notifyListeners();
    await pumpEventQueue();
    expect(mentions.countOf(1), 1);
    mentions.dispose();
  });

  test('a channel that fails to load keeps its count', () async {
    messages[1] = [message('hey @ada')];
    final mentions = build();
    setUnread({1: 1});
    await pumpEventQueue();

    failWith = Exception('offline');
    setUnread({1: 2});
    await pumpEventQueue();

    expect(mentions.countOf(1), 1);
    mentions.dispose();
  });

  // #4349: a branch's unread replies are read too, one page per branch.
  test('counts mentions in side conversations, and the ones outside the '
      'account\'s own branches toward the badge', () async {
    final involved = message(
      'mine',
      author: 7,
      branch: const ChatBranch(replyCount: 2, unreadCount: 1, involved: true),
    );
    final other = message(
      'not mine',
      branch: const ChatBranch(replyCount: 3, unreadCount: 2),
    );
    final quiet = message(
      'read already',
      branch: const ChatBranch(replyCount: 1),
    );
    messages[1] = [involved, other, quiet];
    replies[involved.id] = [
      message('@ada read already', rootId: involved.id),
      message('@ada in mine', rootId: involved.id),
    ];
    replies[other.id] = [
      message('@ada read already', rootId: other.id),
      message('@ada in theirs', rootId: other.id),
      message('@ada mine', author: 7, rootId: other.id),
      message('no mention', rootId: other.id),
    ];
    final mentions = build();
    unread.setChannels([
      const ChatChannel(
        id: 1,
        name: 'c1',
        branchUnreadCount: 1,
        otherBranchUnreadCount: 2,
      ),
    ]);
    await pumpEventQueue();

    expect(calls, [
      'keys 1',
      'messages 1',
      'replies ${involved.id}',
      'replies ${other.id}',
    ]);
    expect(mentions.countOf(1), 2);
    expect(mentions.extraUnreadOf(1), 1);
    expect(mentions.mentionsInBranch(involved.id), 1);
    expect(mentions.mentionsInBranch(other.id), 1);
    expect(mentions.mentionsInBranch(quiet.id), 0);

    // On screen, the badge numbers read zero; the chips keep theirs.
    unread.setViewing(1, focused: true);
    expect(mentions.countOf(1), 0);
    expect(mentions.extraUnreadOf(1), 0);
    expect(mentions.mentionsInBranch(other.id), 1);

    // Read everywhere: it all goes.
    unread.setChannels([const ChatChannel(id: 1, name: 'c1')]);
    expect(mentions.mentionsInBranch(other.id), 0);
    mentions.dispose();
  });

  test('an edited unread message updates the mention count (#3483)', () async {
    messages[1] = [message('hello everyone')];
    final mentions = build();
    setUnread({1: 1});
    await pumpEventQueue();
    expect(mentions.countOf(1), 0);

    messages[1] = [message('hello @ada')];
    events.add(
      const FileEvent(
        kind: 'chat_message_edited',
        path: '',
        data: {'channelId': 1},
      ),
    );
    await pumpEventQueue();
    expect(mentions.countOf(1), 1);

    messages[1] = [message('hello all')];
    events.add(
      const FileEvent(
        kind: 'chat_message_edited',
        path: '',
        data: {'channelId': 1},
      ),
    );
    await pumpEventQueue();
    expect(mentions.countOf(1), 0);
    mentions.dispose();
  });

  test('a quote-reply counts as a mention only when its text mentions the '
      'account, not from envelope metadata (#3483)', () async {
    final quoteWithoutMention = ChatMessage(
      id: nextId++,
      channelId: 1,
      authorId: 8,
      keyVersion: 1,
      ciphertext: encodeAttachmentMessage('sounds good', const [], replyTo: 1),
      createdAt: DateTime.utc(2026, 10, 11),
    );
    final attachmentWithMentionFilename = ChatMessage(
      id: nextId++,
      channelId: 1,
      authorId: 8,
      keyVersion: 1,
      ciphertext: encodeAttachmentMessage('plain caption', [
        AttachmentDescriptor(
          id: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          key: Uint8List(32),
          nonce: Uint8List(16),
          name: '@ada-photo.png',
          mime: 'image/png',
          size: 4,
        ),
      ]),
      createdAt: DateTime.utc(2026, 10, 11),
    );
    final quoteWithMention = ChatMessage(
      id: nextId++,
      channelId: 1,
      authorId: 8,
      keyVersion: 1,
      ciphertext: encodeAttachmentMessage(
        'sounds good @ada',
        const [],
        replyTo: 1,
      ),
      createdAt: DateTime.utc(2026, 10, 11),
    );
    messages[1] = [
      quoteWithoutMention,
      attachmentWithMentionFilename,
      quoteWithMention,
    ];
    final mentions = build();
    setUnread({1: 3});
    await pumpEventQueue();

    expect(mentions.countOf(1), 1);
    mentions.dispose();
  });
}
