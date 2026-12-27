import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart' hide pumpEventQueue;
import 'package:quark/models/chat_cached_window.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat_read_cache.dart';
import '../support/fake_search_index.dart';

final _sent = DateTime.utc(2026, 12, 1, 9);

ChatMessage _message(int id, {int channelId = 4, DateTime? at}) => ChatMessage(
  id: id,
  channelId: channelId,
  authorId: 7,
  keyVersion: 1,
  ciphertext: Uint8List.fromList(utf8.encode('sealed dentist $id')),
  createdAt: at ?? _sent,
);

ChatChannel _channel(int id, {int retentionDays = 0}) => ChatChannel(
  id: id,
  name: 'channel $id',
  permissions: {ChatPermission.readMessages},
  retentionDays: retentionDays,
);

/// What this device keeps of chat for reading offline (#5430): what it
/// survives, what opens it, and what gets rid of it.
void main() {
  late ChatCrypto crypto;
  late FakeChatIdentity account;
  late MemoryChatReadCacheStorage storage;

  setUpAll(() async => crypto = await ChatCrypto.load());
  setUp(() {
    account = FakeChatIdentity(crypto.generateIdentity());
    storage = MemoryChatReadCacheStorage();
  });

  test('every kind survives a restart as it was kept', () async {
    final first = await openReadCache(crypto, account, storage);
    final full = ChatMessage(
      id: 9,
      channelId: 4,
      authorId: 7,
      keyVersion: 2,
      ciphertext: Uint8List.fromList([1, 2, 3]),
      createdAt: _sent,
      editedAt: _sent.add(const Duration(minutes: 1)),
      reactions: [
        ChatReaction(
          id: 1,
          messageId: 9,
          userId: 8,
          keyVersion: 2,
          ciphertext: Uint8List.fromList([4]),
          createdAt: _sent,
        ),
      ],
      poll: ChatPoll(
        closesAt: _sent.add(const Duration(days: 1)),
        allowChange: true,
        anonymous: false,
        resultsAfterClose: true,
        closed: false,
        answers: [
          ChatPollResponse(
            id: 3,
            messageId: 9,
            userId: 8,
            mine: true,
            keyVersion: 2,
            ciphertext: Uint8List.fromList([5]),
          ),
        ],
      ),
      branch: ChatBranch(replyCount: 2, lastReplyAt: _sent, unreadCount: 1),
      saved: true,
    );
    final tombstone = _message(10).tombstone(_sent);
    first
      ..saveChannels([
        ChatChannel(
          id: 4,
          name: 'family',
          topic: 'dinner',
          permissions: {ChatPermission.readMessages},
          anonymous: true,
          selfId: -40,
          retentionDays: 0,
          lastReadMessageId: 9,
          members: const [ChatMemberUser(id: 8, username: 'bob')],
        ),
      ])
      ..saveMembers(4, [
        ChatMember(
          userId: 8,
          name: 'bob',
          permissions: {ChatPermission.sendMessages},
          alias: 'Bobby',
        ),
      ])
      ..saveKeys(
        4,
        ChatChannelKeys(
          currentVersion: 2,
          versions: const [1, 2],
          grants: [
            ChatKeyGrant(
              version: 2,
              userId: 7,
              sealedKey: Uint8List.fromList([6, 7]),
              grantedBy: 8,
              granterSignKey: Uint8List.fromList([8]),
              signature: Uint8List.fromList([9]),
            ),
          ],
          rotationNeeded: false,
        ),
      )
      ..saveWindow(
        4,
        ChatCachedWindow(
          messages: [full, tombstone],
          events: [
            ChatChannelEvent(
              id: 1,
              channelId: 4,
              kind: ChatChannelEvent.keyCreated,
              actorId: 8,
              payload: '{"version":1}',
              createdAt: _sent,
              signature: Uint8List.fromList([1]),
              signerSignKey: Uint8List.fromList([2]),
            ),
          ],
          hasOlder: false,
        ),
      );
    await first.flush();
    first.dispose();

    final second = await openReadCache(crypto, account, storage);
    final channel = (await second.readChannels())!.single;
    expect(channel.name, 'family');
    expect(channel.topic, 'dinner');
    expect(channel.selfId, -40);
    expect(channel.anonymous, isTrue);
    expect(channel.lastReadMessageId, 9);
    expect(channel.permissions, {ChatPermission.readMessages});
    expect(channel.members.single.username, 'bob');
    final member = (await second.readMembers(4))!.single;
    expect(member.alias, 'Bobby');
    expect(member.permissions, {ChatPermission.sendMessages});
    final keys = (await second.readKeys(4))!;
    expect(keys.currentVersion, 2);
    expect(keys.versions, [1, 2]);
    expect(keys.grants.single.sealedKey, [6, 7]);
    expect(keys.grants.single.grantedBy, 8);
    final window = (await second.readWindow(4))!;
    expect(window.hasOlder, isFalse);
    expect(window.events.single.signature, [1]);
    final read = window.messages.first;
    expect(read.ciphertext, [1, 2, 3]);
    expect(read.editedAt, full.editedAt);
    expect(read.reactions.single.ciphertext, [4]);
    expect(read.poll!.answers.single.mine, isTrue);
    expect(read.poll!.closesAt, full.poll!.closesAt);
    expect(read.branch!.replyCount, 2);
    expect(read.saved, isTrue);
    expect(window.messages.last.isDeleted, isTrue);
    expect(window.messages.last.ciphertext, isNull);
    expect(await second.readWindow(5), isNull);
    second.dispose();
  });

  test('a file opens only with both halves of its key', () async {
    final cache = await openReadCache(crypto, account, storage);
    cache.saveChannels([_channel(4)]);
    cache.saveWindow(4, ChatCachedWindow(messages: [_message(1)]));
    await cache.flush();
    cache.dispose();
    final file = storage.files[(account.host, 7, 'window_4')]!;
    final list = storage.files[(account.host, 7, 'channels_0')]!;
    expect(latin1.decode(file), isNot(contains('dentist')));
    expect(latin1.decode(list), isNot(contains('channel 4')));

    final deviceKey = storage.keys[(account.host, 7)]!;
    storage.keys[(account.host, 7)] = base64Encode(List.filled(32, 1));
    final wrongDevice = await openReadCache(crypto, account, storage);
    expect(wrongDevice.isOpen, isTrue);
    expect(await wrongDevice.readWindow(4), isNull);
    expect(storage.names(account.host, 7), ['channels_0']);
    wrongDevice.dispose();

    storage
      ..keys[(account.host, 7)] = deviceKey
      ..files[(account.host, 7, 'window_4')] = file;
    final other = FakeChatIdentity(crypto.generateIdentity());
    final wrongAccount = await openReadCache(crypto, other, storage);
    expect(await wrongAccount.readWindow(4), isNull);
    wrongAccount.dispose();

    storage.files[(account.host, 7, 'window_4')] = file;
    final right = await openReadCache(crypto, account, storage);
    expect((await right.readWindow(4))!.messages.single.id, 1);
    right.dispose();
  });

  test('a file moved to another channel, kind, account or Quark is dropped, '
      'not opened', () async {
    final cache = await openReadCache(crypto, account, storage);
    cache.saveWindow(4, ChatCachedWindow(messages: [_message(1)]));
    await cache.flush();
    final file = storage.files[(account.host, 7, 'window_4')]!;
    final deviceKey = storage.keys[(account.host, 7)]!;

    storage.files[(account.host, 7, 'window_5')] = file;
    expect(await cache.readWindow(5), isNull);
    storage.files[(account.host, 7, 'members_4')] = file;
    expect(await cache.readMembers(4), isNull);
    expect(storage.names(account.host, 7), ['window_4']);
    cache.dispose();

    storage
      ..keys[(account.host, 8)] = deviceKey
      ..files[(account.host, 8, 'window_4')] = file;
    final otherUser = await openReadCache(crypto, account, storage, userId: 8);
    expect(await otherUser.readWindow(4), isNull);
    otherUser.dispose();

    final moved = FakeChatIdentity(account.identity)..host = 'https://b.local';
    storage
      ..keys[(moved.host, 7)] = deviceKey
      ..files[(moved.host, 7, 'window_4')] = file;
    final otherHost = await openReadCache(crypto, moved, storage);
    expect(await otherHost.readWindow(4), isNull);
    otherHost.dispose();
  });

  test('a file cut short is dropped', () async {
    final cache = await openReadCache(crypto, account, storage);
    cache.saveWindow(4, ChatCachedWindow(messages: [_message(1)]));
    await cache.flush();
    final key = (account.host, 7, 'window_4');
    storage.files[key] = storage.files[key]!.sublist(0, 30);

    expect(await cache.readWindow(4), isNull);
    expect(storage.files, isEmpty);
    cache.dispose();
  });

  test('locking writes what is waiting, keeps nothing after, and unlocking '
      'reads it', () async {
    final cache = await openReadCache(
      crypto,
      account,
      storage,
      saveDelay: const Duration(seconds: 2),
    );
    final identity = account.identity;
    cache.saveWindow(4, ChatCachedWindow(messages: [_message(1)]));
    expect(storage.files, isEmpty, reason: 'the save waits for more changes');

    account.identity = null;
    await pumpEventQueue();
    expect(cache.isOpen, isFalse);
    expect(storage.names(account.host, 7), ['window_4']);
    expect(await cache.readWindow(4), isNull);
    cache.saveWindow(4, ChatCachedWindow(messages: [_message(2)]));
    await cache.flush();

    account.identity = identity;
    await pumpEventQueue();
    expect((await cache.readWindow(4))!.messages.single.id, 1);
    cache.dispose();
  });

  test(
    'a deletion is written at once, and a read sees a waiting save',
    () async {
      final cache = await openReadCache(
        crypto,
        account,
        storage,
        saveDelay: const Duration(seconds: 2),
      );
      cache.saveWindow(4, ChatCachedWindow(messages: [_message(1)]));
      expect(storage.files, isEmpty);
      expect((await cache.readWindow(4))!.messages.single.id, 1);

      cache.saveWindow(
        4,
        ChatCachedWindow(messages: [_message(1).tombstone(_sent)]),
        immediate: true,
      );
      await pumpEventQueue();
      final file = storage.files[(account.host, 7, 'window_4')];
      expect(file, isNotNull);
      expect((await cache.readWindow(4))!.messages.single.isDeleted, isTrue);
      cache.dispose();
    },
  );

  test('signing out deletes the key and every file', () async {
    final session = FakeChatSession();
    final cache = await openReadCache(
      crypto,
      account,
      storage,
      session: session,
    );
    cache.saveChannels([_channel(4)]);
    cache.saveWindow(4, ChatCachedWindow(messages: [_message(1)]));
    await cache.flush();
    expect(storage.files, isNotEmpty);

    session.token = null;
    await pumpEventQueue();
    expect(cache.isOpen, isFalse);
    expect(storage.keys, isEmpty);
    expect(storage.files, isEmpty);
    cache.dispose();
  });

  test('a channel no longer listed, or left, loses what was kept', () async {
    final cache = await openReadCache(crypto, account, storage);
    cache.saveChannels([_channel(4), _channel(5), _channel(6)]);
    for (final id in [4, 5, 6]) {
      cache
        ..saveWindow(id, ChatCachedWindow(messages: [_message(1)]))
        ..saveKeys(
          id,
          const ChatChannelKeys(
            currentVersion: 1,
            versions: [1],
            grants: [],
            rotationNeeded: false,
          ),
        )
        ..saveMembers(id, const []);
    }
    await cache.flush();

    cache.saveChannels([_channel(4), _channel(6)]);
    await cache.flush();
    await pumpEventQueue();
    await cache.removeChannel(6);

    expect(storage.names(account.host, 7), [
      'channels_0',
      'keys_4',
      'members_4',
      'window_4',
    ]);
    cache.dispose();
  });

  test('messages past the auto-delete period are left out offline', () async {
    var now = DateTime.utc(2026, 12, 1, 12);
    final cache = await openReadCache(crypto, account, storage, now: () => now);
    cache.saveChannels([_channel(4, retentionDays: 7)]);
    cache.saveWindow(
      4,
      ChatCachedWindow(
        messages: [
          _message(1, at: DateTime.utc(2026, 11, 20)),
          _message(2, at: DateTime.utc(2026, 11, 30)),
        ],
      ),
    );
    await cache.flush();
    cache.dispose();

    now = DateTime.utc(2026, 12, 3);
    final later = await openReadCache(crypto, account, storage, now: () => now);
    await later.readChannels();
    expect((await later.readWindow(4))!.messages.map((m) => m.id), [2]);
    later.dispose();
  });

  test('a channel last written over 30 days ago is dropped', () async {
    var now = DateTime.utc(2026, 10, 1);
    storage.now = () => now;
    final cache = await openReadCache(crypto, account, storage, now: () => now);
    cache.saveChannels([_channel(1), _channel(2)]);
    cache.saveWindow(1, ChatCachedWindow(messages: [_message(1)]));
    await cache.flush();

    now = DateTime.utc(2026, 11, 15);
    cache.saveWindow(2, ChatCachedWindow(messages: [_message(2)]));
    await cache.flush();
    await pumpEventQueue();
    expect(storage.names(account.host, 7), ['channels_0', 'window_2']);
    cache.dispose();
  });

  test('past the size ceiling the channel written longest ago goes, never '
      'the channel list', () async {
    var now = DateTime.utc(2026, 12, 1);
    storage.now = () => now;
    final roomy = await openReadCache(crypto, account, storage, now: () => now);
    roomy.saveChannels([_channel(3), _channel(4)]);
    roomy.saveWindow(3, ChatCachedWindow(messages: [_message(1)]));
    await roomy.flush();
    roomy.dispose();
    final kept = storage.files.values.fold<int>(0, (sum, f) => sum + f.length);

    // Room for what is there, but not for a second channel's messages.
    final tight = await openReadCache(
      crypto,
      account,
      storage,
      now: () => now,
      maxBytes: kept + 10,
    );
    now = now.add(const Duration(minutes: 1));
    tight.saveWindow(4, ChatCachedWindow(messages: [_message(2)]));
    await tight.flush();
    await pumpEventQueue();
    expect(storage.names(account.host, 7), ['channels_0', 'window_4']);
    tight.dispose();
  });

  test('nothing is kept without a keystore', () async {
    storage.keyFails = Exception('no keyring');
    final cache = await openReadCache(crypto, account, storage);
    expect(cache.isOpen, isFalse);
    cache.saveChannels([_channel(4)]);
    await cache.flush();
    expect(storage.files, isEmpty);
    expect(await cache.readChannels(), isNull);
    cache.dispose();
  });
}
