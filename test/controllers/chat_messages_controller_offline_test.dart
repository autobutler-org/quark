import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' hide pumpEventQueue;
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';

import '../support/fake_chat.dart';
import '../support/fake_chat_read_cache.dart';
import '../support/fake_search_index.dart';

const _channel = 7;
final _epoch = DateTime.utc(2026, 12, 1);

List<String?> _texts(ChatMessagesController c) => [
  for (final e in c.entries.whereType<ChatTimelineMessage>()) e.text,
];

List<int> _ids(ChatMessagesController c) => [
  for (final e in c.entries.whereType<ChatTimelineMessage>()) e.message.id,
];

/// A channel read with no connection, and the catch-up when it is back
/// (#5430).
void main() {
  late ChatCrypto crypto;
  late FakeChatIdentity account;
  late MemoryChatReadCacheStorage storage;
  late FakeChatMessagesQuark quark;

  setUpAll(() async => crypto = await ChatCrypto.load());
  setUp(() {
    account = FakeChatIdentity(crypto.generateIdentity());
    storage = MemoryChatReadCacheStorage();
    quark = FakeChatMessagesQuark(
      defaultChannelId: _channel,
      epoch: _epoch,
      crypto: crypto,
      key: crypto.newChannelKey(),
    );
  });

  Future<ChatReadCacheController> cacheNow({
    Duration saveDelay = Duration.zero,
    bool autoDispose = true,
  }) async {
    final cache = await openReadCache(
      crypto,
      account,
      storage,
      saveDelay: saveDelay,
    );
    if (autoDispose) addTearDown(cache.dispose);
    return cache;
  }

  ChatMessagesController clientFor(
    ChatReadCacheController cache, {
    bool autoDispose = true,
    int? rootId,
    Object? fetchMessagesError,
  }) => quark.client(
    FakeChatChannelKeysController.single(
      quark.key!,
      channelId: _channel,
      verifyEvents: true,
    ),
    crypto,
    rootId: rootId,
    readCache: cache,
    fetchMessagesError: fetchMessagesError,
    autoDispose: autoDispose,
  );

  test('a channel read before opens after a restart with the Quark out of '
      'reach', () async {
    quark
      ..postSealed(3)
      ..editSealed(1, 'dentist at noon')
      ..events.add(
        ChatChannelEvent(
          id: 1,
          channelId: _channel,
          kind: ChatChannelEvent.keyCreated,
          actorId: 3,
          payload: '{"version":1}',
          createdAt: _epoch,
        ),
      );
    final cache = await cacheNow(autoDispose: false);
    final first = clientFor(cache, autoDispose: false);
    await first.open();
    expect(first.isFromCache, isFalse);
    await cache.flush();
    first.dispose();
    cache.dispose();
    final file = storage.files[(account.host, 7, 'window_$_channel')]!;
    expect(latin1.decode(file), isNot(contains('dentist')));

    quark.offline = true;
    final restarted = await cacheNow();
    final second = clientFor(restarted);
    await second.open();

    expect(second.error, isNull);
    expect(second.isFromCache, isTrue);
    expect(_texts(second), ['dentist at noon', 'm2', 'm3']);
    expect(second.entries.whereType<ChatTimelineSystem>(), hasLength(1));
    expect(second.hasOlder, isFalse);
  });

  test('with nothing kept, out of reach is the error it was', () async {
    quark
      ..postSealed(1)
      ..offline = true;
    final cache = await cacheNow();
    final client = clientFor(cache);
    await client.open();

    expect(client.error, isA<http.ClientException>());
    expect(client.isFromCache, isFalse);
    expect(client.entries, isEmpty);
  });

  test('a refusal from the Quark never shows what was kept', () async {
    quark.postSealed(2);
    final cache = await cacheNow();
    final first = clientFor(cache, autoDispose: false);
    await first.open();
    await cache.flush();
    first.dispose();

    final refused = clientFor(cache, fetchMessagesError: Exception('403'));
    await refused.open();
    expect(refused.error, isNotNull);
    expect(refused.entries, isEmpty);
  });

  test('back in reach, edits, deletions and new messages made during the '
      'gap land, and the kept copy follows', () async {
    quark.postSealed(3);
    final cache = await cacheNow();
    final first = clientFor(cache, autoDispose: false);
    await first.open();
    await cache.flush();
    first.dispose();

    quark.offline = true;
    final client = clientFor(cache);
    await client.open();
    expect(_texts(client), ['m1', 'm2', 'm3']);

    quark
      ..editSealed(1, 'm1 edited')
      ..deleteSealed(2)
      ..postSealed(2)
      ..offline = false
      ..pages.clear();
    quark.reconnects.add(null);
    await pumpEventQueue();
    await pumpEventQueue();

    expect(client.isFromCache, isFalse);
    expect(client.error, isNull);
    expect(_texts(client), ['m1 edited', null, 'm3', 'm4', 'm5']);
    expect(quark.pages, ['after=0']);
    await cache.flush();
    final kept = (await cache.readWindow(_channel))!.messages;
    expect(kept.map((m) => m.id), [1, 2, 3, 4, 5]);
    expect(kept[1].isDeleted, isTrue);
    expect(kept[1].ciphertext, isNull);
  });

  test('a deletion heard live leaves the disk at once', () async {
    quark.postSealed(2);
    final cache = await cacheNow(
      saveDelay: const Duration(minutes: 5),
      autoDispose: false,
    );
    final client = clientFor(cache);
    await client.open();
    await cache.flush();
    final before = storage.files[(account.host, 7, 'window_$_channel')]!;

    quark.live.add(
      const FileEvent(
        kind: 'chat_message_deleted',
        path: '',
        data: {'channelId': _channel, 'messageId': 2},
      ),
    );
    await pumpEventQueue();
    await pumpEventQueue();

    final after = storage.files[(account.host, 7, 'window_$_channel')]!;
    expect(after, isNot(before), reason: 'not waiting out the save delay');
    cache.dispose();
    final reopened = await cacheNow();
    final kept = (await reopened.readWindow(_channel))!.messages;
    expect(kept.last.isDeleted, isTrue);
    expect(kept.last.ciphertext, isNull);
  });

  test('a message gone from the Quark is dropped on catch-up', () async {
    quark.postSealed(3);
    final cache = await cacheNow();
    final client = clientFor(cache);
    await client.open();

    // Past the channel's auto-delete period, the Quark no longer lists it.
    quark.messages.removeWhere((m) => m.id == 2);
    await client.catchUp();

    expect(_ids(client), [1, 3]);
    await cache.flush();
    expect((await cache.readWindow(_channel))!.messages.map((m) => m.id), [
      1,
      3,
    ]);
  });

  test('only the newest 500 are kept, and catch-up reads no more than that '
      'again', () async {
    const window = ChatConfig.readCacheMessagesPerChannel;
    quark.postSealed(window + 150);
    final cache = await cacheNow();
    final client = clientFor(cache);
    await client.open();
    while (client.hasOlder) {
      await client.loadOlder();
    }
    expect(_ids(client), hasLength(window + 150));

    await cache.flush();
    final kept = (await cache.readWindow(_channel))!;
    expect(kept.messages, hasLength(window));
    expect(kept.messages.first.id, 151);
    expect(kept.hasOlder, isTrue);

    quark.pages.clear();
    await client.catchUp();
    expect(quark.pages, ['after=150', 'after=350', 'after=550']);
    expect(_ids(client).first, 151, reason: 'what was not read again is gone');
    expect(_ids(client), hasLength(window));
    expect(client.hasOlder, isTrue);
  });

  test('more than 500 new messages starts over at the newest page', () async {
    const window = ChatConfig.readCacheMessagesPerChannel;
    quark.postSealed(3);
    final cache = await cacheNow();
    final first = clientFor(cache, autoDispose: false);
    await first.open();
    await cache.flush();
    first.dispose();

    quark.offline = true;
    final client = clientFor(cache);
    await client.open();
    expect(_ids(client), [1, 2, 3]);

    quark
      ..postSealed(window + 400)
      ..offline = false
      ..pages.clear();
    await client.open();

    expect(client.isFromCache, isFalse);
    expect(quark.pages.last, 'newest');
    expect(quark.pages.length, lessThanOrEqualTo(5));
    expect(_ids(client), hasLength(ChatMessagesController.pageSize));
    expect(_ids(client).last, window + 403);
    expect(client.hasOlder, isTrue);
    await cache.flush();
    expect(
      (await cache.readWindow(_channel))!.messages.first.id,
      window + 403 - ChatMessagesController.pageSize + 1,
    );
  });

  test('a side conversation is not kept', () async {
    quark.postSealed(1);
    final cache = await cacheNow();
    final branch = clientFor(cache, rootId: 1);
    await branch.open();
    await cache.flush();
    expect(storage.files, isEmpty);
  });
}
