import 'package:flutter_test/flutter_test.dart' hide pumpEventQueue;
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_search_index_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_search_entry.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';

import '../support/fake_chat.dart';
import '../support/fake_search_index.dart';

ChatTimelineMessage said(int id, String? text) => ChatTimelineMessage(
  message: ChatMessage(
    id: id,
    channelId: 1,
    authorId: 7,
    keyVersion: 1,
    ciphertext: null,
    createdAt: DateTime.utc(2026, 9, 25).add(Duration(minutes: id)),
  ),
  state: text == null ? ChatMessageState.deleted : ChatMessageState.ready,
  text: text,
);

/// Searching the messages saved on the device from the chat page (#2429).
void main() {
  late ChatCrypto crypto;
  late FakeChatIdentity account;
  late ChatSearchIndexController index;
  late FakeChat chat;
  late ChatController c;

  setUpAll(() async => crypto = await ChatCrypto.load());
  setUp(() async {
    account = FakeChatIdentity(crypto.generateIdentity());
    index = await openSearchIndex(crypto, account, MemoryChatSearchStorage());
    chat = FakeChat(searchIndex: index)
      ..entries[1] = [said(501, 'Lunch at noon?'), said(502, 'See you')];
    c = chat.controller..select('general');
    await c.refresh();
    chat.opened[1]!.setEntries(chat.entries[1]!);
  });
  tearDown(() {
    c.dispose();
    index.dispose();
  });

  List<int>? results() => c.searchResults?.map((r) => r.id).toList();

  test('saves what the channel opens, and follows it', () {
    c
      ..toggleSearch()
      ..search('lunch');
    expect(c.searchesSaved, isTrue);
    expect(results(), [501]);
    expect(c.searchMatchCount, 1);

    chat.opened[1]!.setEntries([
      said(501, null),
      said(502, 'See you'),
      said(503, 'lunch again'),
    ]);
    expect(results(), [503]);
  });

  test('finds a saved message that is not loaded, and goes to it', () async {
    index.putAll(1, [
      ChatSearchEntry(
        id: 3,
        authorId: 7,
        sentAt: DateTime.utc(2026),
        text: 'old lunch',
      ),
    ]);
    chat.opened[1]!.fakeHistory = [said(3, 'old lunch')];
    c.toggleSearch();
    await pumpEventQueue();
    c.search('lunch');
    expect(results(), [501, 3]);

    c.openSearchResult(3);
    expect(c.isSearching, isFalse);
    expect(c.channelJumpId, '3');
  });

  test('a message deleted while away never shows', () async {
    index.putAll(1, [
      for (final id in [3, 4])
        ChatSearchEntry(
          id: id,
          authorId: 7,
          sentAt: DateTime.utc(2026),
          text: 'lunch',
        ),
    ]);
    chat.opened[1]!.fakeHistory = [said(3, null), said(4, 'lunch')];
    c
      ..toggleSearch()
      ..search('lunch');
    expect(c.isReadingHistory, isTrue);
    expect(results(), [501]);

    await pumpEventQueue();
    expect(c.isReadingHistory, isFalse);
    expect(results(), [501, 4]);
    expect(index.search(1, 'lunch').map((e) => e.id), [501, 4]);

    // Checked once: opening the search again reads nothing.
    c
      ..toggleSearch()
      ..toggleSearch();
    await pumpEventQueue();
    expect(chat.opened[1]!.historyReads, [501]);
  });

  test('what is typed asks the Quark for nothing', () async {
    c.toggleSearch();
    await pumpEventQueue();
    final reads = chat.opened[1]!.historyReads.length;
    final calls = chat.calls.length;
    c
      ..search('l')
      ..search('lunch')
      ..search('nothing');
    await pumpEventQueue();
    expect(chat.opened[1]!.historyReads, hasLength(reads));
    expect(chat.calls, hasLength(calls));
  });

  test('saves every older message on request, page by page', () async {
    const page = ChatMessagesService.maxPage;
    chat.opened[1]!.fakeHistory = [
      for (var id = 1; id <= page * 2; id++) said(id, 'supper $id'),
    ];
    c.toggleSearch();
    expect(c.canSaveOlderMessages, isTrue);
    await c.saveOlderMessages();

    expect(chat.opened[1]!.historyReads, [501, page + 1, 1]);
    expect(c.canSaveOlderMessages, isFalse);
    c.search('supper');
    expect(c.searchMatchCount, page * 2);
  });

  test('a failed read says so and keeps what is saved', () async {
    index.putAll(1, [
      ChatSearchEntry(
        id: 3,
        authorId: 7,
        sentAt: DateTime.utc(2026),
        text: 'lunch',
      ),
    ]);
    chat.opened[1]!.onReadHistory = () async => throw Exception('offline');
    c
      ..toggleSearch()
      ..search('lunch');
    await pumpEventQueue();
    expect(c.saveOlderError, isNull);
    expect(results(), [501, 3]);

    await c.saveOlderMessages();
    expect(c.saveOlderError, isNotNull);
    expect(c.isReadingHistory, isFalse);
    expect(c.canSaveOlderMessages, isTrue);
    c.toggleSearch();
    expect(c.saveOlderError, isNull);
  });

  test('a channel no longer listed is no longer saved', () async {
    chat.channels.removeWhere((ch) => ch.id == 1);
    chat.events.add(FileEvent(kind: 'resync', path: ''));
    await pumpEventQueue();
    expect(index.search(1, 'lunch'), isEmpty);
  });

  test('locking falls back to nothing saved', () {
    account.identity = null;
    expect(c.searchesSaved, isFalse);
    c
      ..toggleSearch()
      ..search('lunch');
    expect(c.searchResults, isNull);
    expect(c.searchMatchCount, 1);
  });
}
