import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_pins_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';

/// Pure-Dart unit tests for [ChatPinsController] (#5498) — runs without
/// `WidgetsFlutterBinding` to verify no platform channels are touched eagerly,
/// on-device decryption, late-joiner key-waiting state, 25-pin cap errors via
/// [Errors.chatPin], optimistic unpin rollback, and live event reconciliation.
void main() {
  final sentAt = DateTime.utc(2026, 9, 24, 9);
  final pinnedAt = DateTime.utc(2026, 9, 25, 10);

  ChatMessage message(
    int id,
    String text, {
    int channelId = 7,
    int authorId = 3,
    int keyVersion = 1,
  }) => ChatMessage(
    id: id,
    channelId: channelId,
    authorId: authorId,
    keyVersion: keyVersion,
    ciphertext: Uint8List.fromList(utf8.encode(text)),
    createdAt: sentAt,
  );

  ChatPinnedMessage pinned(
    ChatMessage m, {
    int pinnedBy = 8,
    String pinnedByName = 'carol',
  }) => ChatPinnedMessage(
    pinnedAt: pinnedAt,
    pinnedBy: pinnedBy,
    pinnedByName: pinnedByName,
    message: m,
  );

  late Map<int, List<ChatPinnedMessage>> server;
  late Set<(int, int)> missingKeys;
  late List<int> keysAsked;
  late List<String> calls;
  late StreamController<FileEvent> events;
  late ChangeNotifier keys;
  Object? failNext;

  ChatPinsController buildController() => ChatPinsController(
    fetchPins: (channelId) async {
      final error = failNext;
      failNext = null;
      if (error != null) throw error;
      return (
        pins: List<ChatPinnedMessage>.of(server[channelId] ?? const []),
        maxPins: ChatPinsController.defaultMaxPins,
      );
    },
    pinMessage: (channelId, messageId) async {
      calls.add('pin $channelId:$messageId');
      final error = failNext;
      failNext = null;
      if (error != null) throw error;
      final list = server[channelId] ?? <ChatPinnedMessage>[];
      if (list.length >= ChatPinsController.defaultMaxPins) {
        throw const ApiException(409, 'pin');
      }
      final entry = pinned(
        message(messageId, 'newly pinned $messageId', channelId: channelId),
      );
      server[channelId] = [entry, ...list];
      return entry;
    },
    unpinMessage: (channelId, messageId) async {
      calls.add('unpin $channelId:$messageId');
      final error = failNext;
      failNext = null;
      if (error != null) throw error;
      server[channelId] = [
        for (final p in server[channelId] ?? const [])
          if (p.message.id != messageId) p,
      ];
    },
    ensureKeys: (channelId) async {
      keysAsked.add(channelId);
      return true;
    },
    openMessage: (m) => missingKeys.contains((m.channelId, m.keyVersion))
        ? null
        : Uint8List.fromList(m.ciphertext!),
    isUnlocked: () => true,
    keyChanges: keys,
    events: events.stream,
  );

  FileEvent event(String kind, Map<String, Object?> data) =>
      FileEvent(kind: kind, path: '', data: jsonDecode(jsonEncode(data)));

  setUp(() {
    server = {
      7: [
        pinned(message(2, 'Gate code: 4819')),
        pinned(message(1, 'Wi-Fi: cabin-guest')),
      ],
      9: [pinned(message(99, 'Other room note', channelId: 9))],
    };
    missingKeys = {};
    keysAsked = [];
    calls = [];
    events = StreamController<FileEvent>.broadcast();
    keys = ChangeNotifier();
    failNext = null;
  });

  tearDown(() => events.close());

  test(
    'loads active channel pins, decrypts previews, and tracks pinnedIds',
    () async {
      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);

      await c.load();
      expect(c.count, 2);
      expect(c.pinnedIds, {2, 1});
      expect(c.isPinned(2), isTrue);
      expect(c.isPinned(99), isFalse);
      expect(c.lineOf(2), 'Gate code: 4819');
      expect(c.lineOf(1), 'Wi-Fi: cabin-guest');

      final items = c.items(
        authorName: (id) => 'user-$id',
        pinnerName: (id, fallback) => fallback,
      );
      expect(items.first.authorName, 'user-3');
      expect(items.first.pinnedByName, 'carol');
      expect(items.first.waitingForKey, isFalse);

      // Switching channels clears old pins and loads the new channel's pins.
      c.setChannel(9);
      await pumpEventQueue();
      expect(c.pinnedIds, {99});
      expect(c.lineOf(99), 'Other room note');
    },
  );

  test(
    'late joiner missing keyVersion gets waitingForKey and opens when key arrives',
    () async {
      missingKeys = {(7, 1)};
      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);

      await c.load();
      expect(keysAsked, [7]);
      expect(c.isWaitingForKey(2), isTrue);
      expect(c.lineOf(2), isNull);
      expect(c.items(authorName: (id) => 'u$id').first.waitingForKey, isTrue);

      // A key holder comes online and shares version 1.
      missingKeys = {};
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      keys.notifyListeners();

      expect(c.isWaitingForKey(2), isFalse);
      expect(c.lineOf(2), 'Gate code: 4819');
      expect(c.items(authorName: (id) => 'u$id').first.waitingForKey, isFalse);
    },
  );

  test(
    'pin, unpin, optimistic rollback on refusal, and 25-pin cap error routing',
    () async {
      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);
      await c.load();

      await c.pin(10);
      expect(c.pinnedIds, {10, 2, 1});
      expect(c.pins.first.message.id, 10);

      await c.unpin(2);
      expect(c.pinnedIds, {10, 1});

      // Unpin failure rolls the removed pin back into place.
      failNext = const ApiException(403, 'unpin');
      await expectLater(c.unpin(1), throwsA(isA<ApiException>()));
      expect(c.isPinned(1), isTrue);

      // 25-pin cap 409 routes cleanly through Errors.chatPin.
      server[7] = [for (var i = 1; i <= 25; i++) pinned(message(i, 'note $i'))];
      await c.load();
      expect(c.isAtCapacity, isTrue);

      Object? caught;
      try {
        await c.pin(26);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<ApiException>());
      expect(
        Errors.chatPin(caught, 'pin the message'),
        Errors.chatPinLimitReached,
      );
    },
  );

  test(
    'reconciles chat_pins_changed, chat_message_deleted, and chat_message_edited',
    () async {
      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);
      await c.load();

      // Another channel's event is ignored.
      events.add(
        event('chat_pins_changed', {
          'channelId': 9,
          'messageId': 1,
          'pinned': false,
        }),
      );
      await pumpEventQueue();
      expect(c.isPinned(1), isTrue);

      // Deleting a pinned message drops it at once.
      events.add(
        event('chat_message_deleted', {'channelId': 7, 'messageId': 2}),
      );
      await pumpEventQueue();
      expect(c.pinnedIds, {1});

      // Remote pin triggers reload of the active channel's pin list.
      server[7] = [
        pinned(message(5, 'New standing fact')),
        pinned(message(1, 'Wi-Fi: cabin-guest')),
      ];
      events.add(
        event('chat_pins_changed', {
          'channelId': 7,
          'messageId': 5,
          'pinned': true,
        }),
      );
      await pumpEventQueue();
      expect(c.pinnedIds, {5, 1});
      expect(c.lineOf(5), 'New standing fact');

      // Editing a pinned message updates its decrypted preview in place.
      final edited = message(5, 'Updated standing fact');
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
      expect(c.lineOf(5), 'Updated standing fact');

      // Remote unpin drops the item.
      events.add(
        event('chat_pins_changed', {
          'channelId': 7,
          'messageId': 5,
          'pinned': false,
        }),
      );
      await pumpEventQueue();
      expect(c.pinnedIds, {1});
    },
  );
}
