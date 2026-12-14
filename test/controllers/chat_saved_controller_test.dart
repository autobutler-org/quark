import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_saved_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';

/// The saved list (#3562): pages, lines opened on the device, removal that
/// goes back on a refusal, and events that keep it current.
void main() {
  final at = DateTime.utc(2026, 9, 24, 9);

  /// A message whose "ciphertext" is its text, opened as is by the fake,
  /// unless [locked] leaves it waiting for its key.
  ChatMessage message(int id, String text, {int channelId = 7}) => ChatMessage(
    id: id,
    channelId: channelId,
    authorId: 3,
    keyVersion: 1,
    ciphertext: Uint8List.fromList(utf8.encode(text)),
    createdAt: at,
  );

  ChatSavedMessage saved(int id, ChatMessage m) =>
      ChatSavedMessage(id: id, savedAt: at, message: m);

  late List<ChatSavedMessage> server;
  late Set<int> keyless;
  late List<int> keysAsked;
  late List<(int, bool)> calls;
  late StreamController<FileEvent> events;
  late ChangeNotifier keys;
  Object? failNext;

  ChatSavedController controller({int pageSize = 50}) => ChatSavedController(
    fetchSaved: ({before}) async {
      final from = before == null
          ? server
          : server.where((s) => s.id < before).toList();
      final page = from.take(pageSize).toList();
      return (
        saved: page,
        nextBefore: page.length == pageSize ? page.last.id : null,
      );
    },
    setSaved: (id, {required saved}) async {
      calls.add((id, saved));
      final error = failNext;
      failNext = null;
      if (error != null) throw error;
    },
    ensureKeys: (channelId) async {
      keysAsked.add(channelId);
      return true;
    },
    openMessage: (m) => keyless.contains(m.channelId)
        ? null
        : Uint8List.fromList(m.ciphertext!),
    isUnlocked: () => true,
    keyChanges: keys,
    events: events.stream,
  );

  FileEvent event(String kind, Map<String, Object> data) =>
      FileEvent(kind: kind, path: '', data: jsonDecode(jsonEncode(data)));

  setUp(() {
    server = [
      saved(20, message(2, 'the recipe')),
      saved(10, message(1, 'the address', channelId: 9)),
    ];
    keyless = {};
    keysAsked = [];
    calls = [];
    events = StreamController<FileEvent>.broadcast();
    keys = ChangeNotifier();
    failNext = null;
  });

  tearDown(() => events.close());

  test('loads pages and opens each line on the device', () async {
    final c = controller(pageSize: 1);
    await c.load();
    expect([for (final s in c.saved) s.message.id], [2]);
    expect(c.lineOf(2), 'the recipe');
    expect(c.hasMore, isTrue);

    await c.load(more: true);
    await c.load(more: true);
    expect([for (final s in c.saved) s.message.id], [2, 1]);
    expect(c.hasMore, isFalse);

    final items = c.items((id) => id == 7 ? '#family' : 'Bob');
    expect(items.map((i) => i.channelName), ['#family', 'Bob']);
    expect(items.first.line, 'the recipe');
  });

  test('a message without its key waits, then opens when it lands', () async {
    keyless = {9};
    final c = controller();
    await c.load();
    expect(c.lineOf(1), isNull);
    expect(keysAsked, [9]);

    keyless = {};
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    keys.notifyListeners();
    expect(c.lineOf(1), 'the address');
  });

  test('remove takes it off at once, and puts it back on a refusal', () async {
    final c = controller();
    await c.load();

    await c.remove(2);
    expect([for (final s in c.saved) s.message.id], [1]);
    expect(calls, [(2, false)]);

    failNext = ApiException(500, 'unsave');
    await expectLater(c.remove(1), throwsA(isA<ApiException>()));
    expect([for (final s in c.saved) s.message.id], [1]);
  });

  test('events drop, add and edit what is listed', () async {
    final c = controller();
    await c.load();

    events.add(event('chat_message_deleted', {'channelId': 7, 'messageId': 2}));
    await pumpEventQueue();
    expect([for (final s in c.saved) s.message.id], [1]);

    events.add(event('chat_saved_changed', {'messageId': 1, 'saved': false}));
    await pumpEventQueue();
    expect(c.saved, isEmpty);

    server = [saved(30, message(5, 'saved elsewhere'))];
    events.add(
      event('chat_saved_changed', {
        'messageId': 5,
        'channelId': 7,
        'saved': true,
      }),
    );
    await pumpEventQueue();
    expect(c.lineOf(5), 'saved elsewhere');

    final edited = message(5, 'edited text');
    events.add(
      event('chat_message_edited', {
        'channelId': 7,
        'message': {
          'id': edited.id,
          'channelId': edited.channelId,
          'authorId': edited.authorId,
          'keyVersion': edited.keyVersion,
          'ciphertext': base64Encode(edited.ciphertext!),
          'createdAt': edited.createdAt.toIso8601String(),
        },
      }),
    );
    await pumpEventQueue();
    expect(c.lineOf(5), 'edited text');
  });
}
