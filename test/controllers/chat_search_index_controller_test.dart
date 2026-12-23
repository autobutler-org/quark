import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' hide pumpEventQueue;
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_search_entry.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_search_index.dart';

ChatSearchEntry said(int id, String text, {DateTime? at}) => ChatSearchEntry(
  id: id,
  authorId: 7,
  sentAt: at ?? DateTime.utc(2026, 12, 1),
  text: text,
);

ChatChannel channel(int id, {bool canRead = true, int retentionDays = 0}) =>
    ChatChannel(
      id: id,
      name: 'c$id',
      permissions: {if (canRead) ChatPermission.readMessages},
      retentionDays: retentionDays,
    );

/// The messages this device saves for search (#2429): what they survive, and
/// what gets rid of them.
void main() {
  late ChatCrypto crypto;
  late FakeChatIdentity account;
  late MemoryChatSearchStorage storage;

  setUpAll(() async => crypto = await ChatCrypto.load());
  setUp(() {
    account = FakeChatIdentity(crypto.generateIdentity());
    storage = MemoryChatSearchStorage();
  });

  List<int> found(dynamic index, int channelId, String query) => [
    for (final e in index.search(channelId, query)) e.id as int,
  ];

  test('finds saved text whatever its case or accent, newest first', () async {
    final index = await openSearchIndex(crypto, account, storage);
    index.putAll(1, [said(1, 'Café at noon'), said(2, 'no'), said(3, 'CAFE')]);

    expect(found(index, 1, ' cafe '), [3, 1]);
    expect(found(index, 1, '  '), isEmpty);
    expect(found(index, 2, 'cafe'), isEmpty);
    index.dispose();
  });

  test('survives a restart', () async {
    final first = await openSearchIndex(crypto, account, storage);
    first.replaceRange(1, [said(1, 'lunch')], from: 0, before: 5);
    first.dispose();

    final second = await openSearchIndex(crypto, account, storage);
    expect(found(second, 1, 'lunch'), [1]);
    expect(second.search(1, 'lunch').single.authorId, 7);
    expect(second.search(1, 'lunch').single.sentAt, DateTime.utc(2026, 12, 1));
    expect(second.isComplete(1), isTrue);
    expect(second.isChecked(1), isFalse);
    second.dispose();
  });

  test('the file reads as nothing without both halves of its key', () async {
    final index = await openSearchIndex(crypto, account, storage);
    index.putAll(1, [said(1, 'dentist on tuesday')]);
    index.dispose();
    final file = storage.files[account.host]!;
    expect(latin1.decode(file), isNot(contains('dentist')));

    final deviceKey = storage.keys[account.host]!;
    storage.keys[account.host] = base64Encode(List.filled(32, 1));
    final wrongDevice = await openSearchIndex(crypto, account, storage);
    expect(wrongDevice.isOpen, isTrue);
    expect(found(wrongDevice, 1, 'dentist'), isEmpty);
    wrongDevice.dispose();

    storage
      ..keys[account.host] = deviceKey
      ..files[account.host] = file;
    final other = FakeChatIdentity(crypto.generateIdentity());
    final wrongAccount = await openSearchIndex(crypto, other, storage);
    expect(found(wrongAccount, 1, 'dentist'), isEmpty);
    wrongAccount.dispose();

    storage.files[account.host] = file;
    final right = await openSearchIndex(crypto, account, storage);
    expect(found(right, 1, 'dentist'), [1]);
    right.dispose();
  });

  test('locking forgets everything in memory and unlocking reads it', () async {
    final index = await openSearchIndex(crypto, account, storage);
    final identity = account.identity;
    index.putAll(1, [said(1, 'lunch')]);

    account.identity = null;
    expect(index.isOpen, isFalse);
    expect(found(index, 1, 'lunch'), isEmpty);
    index.putAll(1, [said(2, 'lunch')]);

    account.identity = identity;
    await pumpEventQueue();
    expect(found(index, 1, 'lunch'), [1]);
    index.dispose();
  });

  test('each Quark has its own', () async {
    final index = await openSearchIndex(crypto, account, storage);
    index
      ..keepChannels([channel(1)])
      ..putAll(1, [said(1, 'lunch')]);
    account
      ..host = 'https://other.local'
      ..identity = crypto.generateIdentity();
    await pumpEventQueue();

    expect(found(index, 1, 'lunch'), isEmpty);
    index.putAll(2, [said(1, 'supper')]);
    expect(found(index, 2, 'supper'), [1]);
    expect(storage.files.keys, contains('https://quark.local'));
    index.dispose();
  });

  test('a channel the account left is gone, from the file too', () async {
    final index = await openSearchIndex(crypto, account, storage);
    index
      ..putAll(1, [said(1, 'lunch')])
      ..putAll(2, [said(2, 'lunch')])
      ..putAll(3, [said(3, 'lunch')])
      ..keepChannels([channel(1), channel(3, canRead: false)]);
    expect(found(index, 1, 'lunch'), [1]);
    expect(found(index, 2, 'lunch'), isEmpty);
    expect(found(index, 3, 'lunch'), isEmpty);
    index
      ..putAll(2, [said(2, 'lunch')])
      ..dispose();

    final again = await openSearchIndex(crypto, account, storage);
    expect(found(again, 2, 'lunch'), isEmpty);
    expect(found(again, 3, 'lunch'), isEmpty);
    again.dispose();
  });

  test('a message past the auto-delete period is gone', () async {
    final index = await openSearchIndex(
      crypto,
      account,
      storage,
      now: () => DateTime.utc(2026, 12, 20),
    );
    index
      ..putAll(1, [
        said(1, 'lunch', at: DateTime.utc(2026, 12, 1)),
        said(2, 'lunch', at: DateTime.utc(2026, 12, 18)),
      ])
      ..keepChannels([channel(1, retentionDays: 7)]);
    expect(found(index, 1, 'lunch'), [2]);
    expect(index.oldestIn(1), 2);
    index.dispose();
  });

  test('deletes and edits drop the old text as they are heard', () async {
    final events = StreamController<FileEvent>.broadcast(sync: true);
    final index = await openSearchIndex(
      crypto,
      account,
      storage,
      events: events.stream,
    );
    index.putAll(1, [said(1, 'lunch'), said(2, 'lunch'), said(3, 'lunch')]);
    events
      ..add(
        FileEvent(
          kind: 'chat_message_deleted',
          path: '',
          data: const {'channelId': 1, 'messageId': 1},
        ),
      )
      ..add(
        FileEvent(
          kind: 'chat_message_edited',
          path: '',
          data: const {
            'channelId': 1,
            'message': {'id': 2},
          },
        ),
      );
    expect(found(index, 1, 'lunch'), [3]);

    index.markChecked(1);
    events.add(FileEvent(kind: 'resync', path: ''));
    expect(index.isChecked(1), isFalse);
    index.dispose();
    await events.close();
  });

  test('a page of history replaces what was saved in its range', () async {
    final index = await openSearchIndex(crypto, account, storage);
    index
      ..putAll(1, [for (var i = 1; i <= 6; i++) said(i, 'old $i')])
      ..replaceRange(1, [said(4, 'new 4')], from: 3, before: 6);
    expect(found(index, 1, 'old'), [6, 2, 1]);
    expect(found(index, 1, 'new'), [4]);
    expect(index.isComplete(1), isFalse);
    index.dispose();
  });

  test('a full index drops the oldest messages first', () async {
    final index = await openSearchIndex(
      crypto,
      account,
      storage,
      maxChars: 200,
    );
    index
      ..replaceRange(1, [said(1, 'lunch')], from: 0, before: 2)
      ..putAll(2, [said(2, 'lunch'), said(3, 'lunch')]);
    expect(index.isFull, isTrue);
    expect(found(index, 1, 'lunch'), isEmpty);
    expect(index.isComplete(1), isFalse);
    expect(found(index, 2, 'lunch'), [3, 2]);
    index.dispose();
  });

  test('without a keystore nothing is kept', () async {
    storage.keyFails = StateError('no keyring');
    final index = await openSearchIndex(crypto, account, storage);
    index.putAll(1, [said(1, 'lunch')]);
    expect(index.isOpen, isFalse);
    expect(found(index, 1, 'lunch'), isEmpty);
    index.dispose();
    expect(storage.files, isEmpty);
  });
}
