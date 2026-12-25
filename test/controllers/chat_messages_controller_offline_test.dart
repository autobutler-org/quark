import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' hide pumpEventQueue;
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/fake_chat_read_cache.dart';
import '../support/fake_search_index.dart';

const _channel = 7;
final _epoch = DateTime.utc(2026, 12, 1);

/// The one channel key, held by hand.
class _Keys extends ChatChannelKeysController {
  _Keys(this.key);

  final SecureKey key;

  @override
  Future<bool> ensureKeys(int channelId) async => false;

  @override
  SecureKey? keyFor(int channelId, int version) => version == 1 ? key : null;

  @override
  int currentVersion(int channelId) => 1;

  @override
  bool verifyEvent(ChatChannelEvent event) => true;
}

/// A Quark holding one channel's messages, which a test takes out of reach.
class _Quark {
  _Quark(this.crypto, this.key);

  final ChatCrypto crypto;
  final SecureKey key;
  final List<ChatMessage> messages = [];
  final List<ChatChannelEvent> events = [];
  final live = StreamController<FileEvent>.broadcast();
  final reconnects = StreamController<void>.broadcast();
  bool offline = false;

  /// Every page asked for while in reach, as `after=N` or `newest`.
  final List<String> pages = [];
  int _nextId = 1;

  Uint8List _seal(String text) => crypto.encrypt(
    utf8.encode(text),
    key,
    additionalData: crypto.messageAad(channelId: _channel, keyVersion: 1),
  );

  /// Stores [count] messages reading `m<id>`.
  void post(int count, {DateTime? at}) {
    for (var i = 0; i < count; i++) {
      final id = _nextId++;
      messages.add(
        ChatMessage(
          id: id,
          channelId: _channel,
          authorId: 3,
          keyVersion: 1,
          ciphertext: _seal('m$id'),
          createdAt: at ?? _epoch.add(Duration(seconds: id)),
        ),
      );
    }
  }

  void edit(int id, String text) {
    final i = messages.indexWhere((m) => m.id == id);
    final m = messages[i];
    messages[i] = ChatMessage(
      id: m.id,
      channelId: m.channelId,
      authorId: m.authorId,
      keyVersion: 1,
      ciphertext: _seal(text),
      createdAt: m.createdAt,
      editedAt: _epoch.add(const Duration(days: 1)),
    );
  }

  void delete(int id) {
    final i = messages.indexWhere((m) => m.id == id);
    messages[i] = messages[i].tombstone(_epoch.add(const Duration(days: 1)));
  }

  ChatMessagesController client(ChatReadCacheController cache) =>
      ChatMessagesController(
        channelId: _channel,
        keys: _Keys(key),
        crypto: () => crypto,
        readCache: cache,
        currentUserId: () => 2,
        events: live.stream,
        reconnects: reconnects.stream,
        fetchMessages: (channelId, {before, after, limit}) async {
          if (offline) throw http.ClientException('no route');
          final n = limit ?? 50;
          if (after != null) {
            pages.add('after=$after');
            return messages.where((m) => m.id > after).take(n).toList();
          }
          pages.add(before == null ? 'newest' : 'before=$before');
          final older = messages
              .where((m) => before == null || m.id < before)
              .toList();
          return older.sublist(older.length > n ? older.length - n : 0);
        },
        fetchEvents: (channelId, {after = 0}) async {
          if (offline) throw http.ClientException('no route');
          return events.where((e) => e.id > after).toList();
        },
      );
}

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
  late _Quark quark;

  setUpAll(() async => crypto = await ChatCrypto.load());
  setUp(() {
    account = FakeChatIdentity(crypto.generateIdentity());
    storage = MemoryChatReadCacheStorage();
    quark = _Quark(crypto, crypto.newChannelKey());
  });

  Future<ChatReadCacheController> cacheNow() =>
      openReadCache(crypto, account, storage);

  test('a channel read before opens after a restart with the Quark out of '
      'reach', () async {
    quark
      ..post(3)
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
    final cache = await cacheNow();
    final first = quark.client(cache);
    await first.open();
    expect(first.isFromCache, isFalse);
    await cache.flush();
    first.dispose();
    cache.dispose();
    final file = storage.files[(account.host, 7, 'window_$_channel')]!;
    expect(latin1.decode(file), isNot(contains('m1')));

    quark.offline = true;
    final restarted = await cacheNow();
    final second = quark.client(restarted);
    await second.open();

    expect(second.error, isNull);
    expect(second.isFromCache, isTrue);
    expect(_texts(second), ['m1', 'm2', 'm3']);
    expect(second.entries.whereType<ChatTimelineSystem>(), hasLength(1));
    expect(second.hasOlder, isFalse);
    second.dispose();
    restarted.dispose();
  });

  test('with nothing kept, out of reach is the error it was', () async {
    quark
      ..post(1)
      ..offline = true;
    final cache = await cacheNow();
    final client = quark.client(cache);
    await client.open();

    expect(client.error, isA<http.ClientException>());
    expect(client.isFromCache, isFalse);
    expect(client.entries, isEmpty);
    client.dispose();
    cache.dispose();
  });

  test('a refusal from the Quark never shows what was kept', () async {
    quark.post(2);
    final cache = await cacheNow();
    final first = quark.client(cache);
    await first.open();
    await cache.flush();
    first.dispose();

    final refused = ChatMessagesController(
      channelId: _channel,
      keys: _Keys(quark.key),
      crypto: () => crypto,
      readCache: cache,
      events: quark.live.stream,
      reconnects: quark.reconnects.stream,
      fetchMessages: (channelId, {before, after, limit}) async =>
          throw Exception('403'),
      fetchEvents: (channelId, {after = 0}) async => const [],
    );
    await refused.open();
    expect(refused.error, isNotNull);
    expect(refused.entries, isEmpty);
    refused.dispose();
    cache.dispose();
  });

  test('back in reach, edits, deletions and new messages made during the '
      'gap land, and the kept copy follows', () async {
    quark.post(3);
    final cache = await cacheNow();
    final first = quark.client(cache);
    await first.open();
    await cache.flush();
    first.dispose();

    quark.offline = true;
    final client = quark.client(cache);
    await client.open();
    expect(_texts(client), ['m1', 'm2', 'm3']);

    quark
      ..edit(1, 'm1 edited')
      ..delete(2)
      ..post(2)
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
    client.dispose();
    cache.dispose();
  });

  test('a deletion heard live leaves the disk at once', () async {
    quark.post(2);
    final cache = await openReadCache(
      crypto,
      account,
      storage,
      saveDelay: const Duration(minutes: 5),
    );
    final client = quark.client(cache);
    await client.open();
    await cache.flush();
    final before = storage.files[(account.host, 7, 'window_$_channel')]!;

    quark.live.add(
      FileEvent(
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
    client.dispose();
    reopened.dispose();
  });

  test('a message gone from the Quark is dropped on catch-up', () async {
    quark.post(3);
    final cache = await cacheNow();
    final client = quark.client(cache);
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
    client.dispose();
    cache.dispose();
  });

  test('only the newest 500 are kept, and catch-up reads no more than that '
      'again', () async {
    const window = ChatConfig.readCacheMessagesPerChannel;
    quark.post(window + 150);
    final cache = await cacheNow();
    final client = quark.client(cache);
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
    client.dispose();
    cache.dispose();
  });

  test('more than 500 new messages starts over at the newest page', () async {
    const window = ChatConfig.readCacheMessagesPerChannel;
    quark.post(3);
    final cache = await cacheNow();
    final first = quark.client(cache);
    await first.open();
    await cache.flush();
    first.dispose();

    quark.offline = true;
    final client = quark.client(cache);
    await client.open();
    expect(_ids(client), [1, 2, 3]);

    quark
      ..post(window + 400)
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
    client.dispose();
    cache.dispose();
  });

  test('a side conversation is not kept', () async {
    quark.post(1);
    final cache = await cacheNow();
    final branch = ChatMessagesController(
      channelId: _channel,
      rootId: 1,
      keys: _Keys(quark.key),
      crypto: () => crypto,
      readCache: cache,
      events: quark.live.stream,
      reconnects: quark.reconnects.stream,
      fetchMessages: (channelId, {before, after, limit}) async =>
          quark.messages,
      fetchReplies: (rootId, {before, after, limit}) async => const [],
      fetchEvents: (channelId, {after = 0}) async => const [],
    );
    await branch.open();
    await cache.flush();
    expect(storage.files, isEmpty);
    branch.dispose();
    cache.dispose();
  });
}
