/// Pure-Dart unit tests for `ChatRemindersStore` (#5500): strict
/// `(normalizedHost, accountId)` scoping, zero-plaintext JSON persistence,
/// sign-out wipe (`forget`), and host removal wipe (`forgetHost`).
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_message_reminder.dart';
import 'package:quark/services/chat_reminders_store.dart';

void main() {
  test(
    'isolates reminders per (normalizedHost, accountId) and writes zero plaintext',
    () async {
      final kv = MemoryRemindersKeyValue();
      final store = ChatRemindersStore(storage: kv);
      final created = DateTime.utc(2026, 12, 25, 14, 0);
      final dueSoon = DateTime.utc(2026, 12, 25, 14, 30);
      final dueLater = DateTime.utc(2026, 12, 26, 8, 0);

      final rLater = ChatMessageReminder(
        id: ChatMessageReminder.idFor(10, 42),
        channelId: 10,
        messageId: 42,
        remindAt: dueLater,
        createdAt: created,
      );
      final rSoon = ChatMessageReminder(
        id: ChatMessageReminder.idFor(10, 19),
        channelId: 10,
        messageId: 19,
        rootId: 12,
        remindAt: dueSoon,
        createdAt: created,
      );
      final otherAccountReminder = ChatMessageReminder(
        id: ChatMessageReminder.idFor(10, 99),
        channelId: 10,
        messageId: 99,
        remindAt: dueSoon,
        createdAt: created,
      );
      final otherHostReminder = ChatMessageReminder(
        id: ChatMessageReminder.idFor(3, 7),
        channelId: 3,
        messageId: 7,
        remindAt: dueSoon,
        createdAt: created,
      );

      await store.write('HTTPS://Home.Quark.Local/', 1, [rLater, rSoon]);
      await store.write('https://home.quark.local', 2, [otherAccountReminder]);
      await store.write('https://cabin.quark.local', 1, [otherHostReminder]);

      // Normalized host lookup returns reminders sorted by remindAt ascending.
      final account1Home = await store.read('https://home.quark.local', 1);
      expect(account1Home, [rSoon, rLater]);
      expect(await store.read('https://home.quark.local', 2), [
        otherAccountReminder,
      ]);
      expect(await store.read('https://cabin.quark.local', 1), [
        otherHostReminder,
      ]);

      // Verify raw persisted JSON carries only ids and timestamps, zero message
      // text, author name, or channel name.
      final raw =
          kv.entries['chat_message_reminders_v1:https://home.quark.local:1']!;
      final parsed = jsonDecode(raw) as Map<String, dynamic>;
      final rows = (parsed['reminders'] as List).cast<Map<String, dynamic>>();
      expect(rows.first.keys.toSet(), {
        'id',
        'channelId',
        'messageId',
        'rootId',
        'remindAt',
        'createdAt',
      });
      expect(rows.last.keys.toSet(), {
        'id',
        'channelId',
        'messageId',
        'remindAt',
        'createdAt',
      });

      // Sign-out forget wipes only (home, account 1).
      await store.forget('https://home.quark.local/', 1);
      expect(await store.read('https://home.quark.local', 1), isEmpty);
      expect(await store.read('https://home.quark.local', 2), [
        otherAccountReminder,
      ]);
      expect(await store.read('https://cabin.quark.local', 1), [
        otherHostReminder,
      ]);

      // Re-add account 1 on home, then forgetHost wipes every account on home
      // while leaving cabin untouched.
      await store.write('https://home.quark.local', 1, [rSoon]);
      final allHome = await store.readAllForHost('HTTPS://HOME.QUARK.LOCAL/');
      expect(allHome.map((e) => e.accountId).toSet(), {1, 2});

      await store.forgetHost('https://home.quark.local/');
      expect(await store.read('https://home.quark.local', 1), isEmpty);
      expect(await store.read('https://home.quark.local', 2), isEmpty);
      expect(await store.read('https://cabin.quark.local', 1), [
        otherHostReminder,
      ]);
    },
  );

  test(
    'removes key when writing empty list and ignores corrupt JSON',
    () async {
      final kv = MemoryRemindersKeyValue();
      final store = ChatRemindersStore(storage: kv);
      final reminder = ChatMessageReminder(
        id: 'r_1_5',
        channelId: 1,
        messageId: 5,
        remindAt: DateTime.utc(2026, 12, 25, 16, 0),
        createdAt: DateTime.utc(2026, 12, 25, 15, 0),
      );

      await store.write('https://quark.local', 7, [reminder]);
      expect(kv.entries, isNotEmpty);

      await store.write('https://quark.local', 7, const []);
      expect(kv.entries, isEmpty);

      kv.entries[ChatRemindersStore.storageKey('https://quark.local', 7)] =
          '{not-json';
      expect(await store.read('https://quark.local', 7), isEmpty);
    },
  );
}
