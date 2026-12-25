import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' hide pumpEventQueue;
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';
import '../support/fake_chat_read_cache.dart';
import '../support/fake_search_index.dart';

/// Chat opened with the Quark out of reach (#5430): the channel list and the
/// open channel's members come from what this device kept.
void main() {
  late ChatCrypto crypto;
  late FakeChatIdentity account;
  late MemoryChatReadCacheStorage storage;

  setUpAll(() async => crypto = await ChatCrypto.load());
  setUp(() {
    account = FakeChatIdentity(crypto.generateIdentity());
    storage = MemoryChatReadCacheStorage();
  });
  tearDown(ChatController.clearSessionDrafts);

  test('after a restart out of reach, the kept channels and members show '
      'under a banner that says so, until the Quark answers', () async {
    final cache = await openReadCache(crypto, account, storage);
    final before = FakeChat(
      readCache: cache,
      members: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        ChatMember(userId: 8, name: 'bob', permissions: memberSet),
      ],
    );
    await before.controller.refresh();
    expect(before.controller.isShowingSavedMessages, isFalse);
    await cache.flush();
    before.controller.dispose();
    cache.dispose();

    final restarted = await openReadCache(crypto, account, storage);
    var mode = ConnectionMode.offline;
    final connection = ChangeNotifier();
    final chat = FakeChat(
      readCache: restarted,
      connectionMode: () => mode,
      connectionChanges: connection,
    )..unreachable = http.ClientException('no route');
    await chat.controller.refresh();

    final c = chat.controller;
    expect(c.channelsError, isNull);
    expect(c.channels.map((ch) => ch.name), ['general', 'random']);
    expect(c.selectedChannel?.id, 1);
    expect(chat.opened[1]!.opens, 1, reason: 'the kept channel opens');
    expect(c.membersError, isNull);
    expect(c.memberItems.map((m) => m.name), containsAll(['ada', 'bob']));
    expect(c.isShowingSavedMessages, isTrue);
    expect(c.offlineBannerMessage, Errors.chatOfflineShowingSaved);

    // Back in reach: nobody has to ask.
    chat.unreachable = null;
    mode = ConnectionMode.local;
    connection.notifyListeners();
    await pumpEventQueue();
    await pumpEventQueue();
    expect(c.isShowingSavedMessages, isFalse);
    expect(c.offlineBannerMessage, isNull);
    c.dispose();
    restarted.dispose();
  });

  test('with nothing kept, out of reach is the error it was', () async {
    final cache = await openReadCache(crypto, account, storage);
    final chat = FakeChat(readCache: cache)
      ..unreachable = http.ClientException('no route');
    await chat.controller.refresh();

    expect(chat.controller.channelsError, isA<http.ClientException>());
    expect(chat.controller.channels, isEmpty);
    expect(chat.controller.isShowingSavedMessages, isFalse);
    chat.controller.dispose();
    cache.dispose();
  });

  test('a refusal from the Quark never shows the kept list', () async {
    final cache = await openReadCache(crypto, account, storage);
    final before = FakeChat(readCache: cache);
    await before.controller.refresh();
    await cache.flush();
    before.controller.dispose();

    final chat = FakeChat(readCache: cache)..unreachable = Exception('401');
    await chat.controller.refresh();
    expect(chat.controller.channelsError, isNotNull);
    expect(chat.controller.channels, isEmpty);
    chat.controller.dispose();
    cache.dispose();
  });

  test('a list kept while chat was locked shows once it unlocks', () async {
    final cache = await openReadCache(crypto, account, storage);
    final before = FakeChat(readCache: cache);
    await before.controller.refresh();
    await cache.flush();
    before.controller.dispose();
    cache.dispose();

    // The app starts out of reach and chat is still locked: no cache yet.
    final identity = account.identity;
    account.identity = null;
    final restarted = await openReadCache(crypto, account, storage);
    final chat = FakeChat(readCache: restarted, unlocked: false)
      ..unreachable = http.ClientException('no route');
    await chat.controller.refresh();
    expect(chat.controller.channelsError, isNotNull);

    account.identity = identity;
    await pumpEventQueue();
    await chat.controller.unlock('right');
    await pumpEventQueue();
    await pumpEventQueue();
    expect(chat.controller.channelsError, isNull);
    expect(chat.controller.channels, hasLength(2));
    expect(chat.controller.isShowingSavedMessages, isTrue);
    chat.controller.dispose();
    restarted.dispose();
  });

  test('nobody shows as online while the Quark is out of reach', () async {
    var mode = ConnectionMode.local;
    final chat = FakeChat(connectionMode: () => mode)..online.add(8);
    await chat.controller.refresh();
    await pumpEventQueue();
    expect(chat.controller.isOnline(8), isTrue);

    mode = ConnectionMode.offline;
    expect(chat.controller.isOnline(8), isFalse);
    chat.controller.dispose();
  });
}
