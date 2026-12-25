/// Tests on-device scheduled chat message delivery ("Deliver later", #5499):
/// backwards-compatible outbox serialization, holding scheduled entries locally
/// without blocking immediate channel sends, automatic timer delivery at
/// `scheduledFor`, `sendScheduledNow`, edit/cancel while waiting, expiry
/// relative to `scheduledFor`, and end-to-end encrypted dual-time labeling
/// (`"Scheduled HH:mm · Sent HH:mm"`) when delivered late after being offline.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_outbox_codec.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/memory_outbox_storage.dart';

class _ScheduledTimer {
  _ScheduledTimer(this.dueAt, this.callback);

  final DateTime dueAt;
  final void Function() callback;
  bool canceled = false;
}

class _FakeClockScheduler {
  _FakeClockScheduler(this.now);

  DateTime now;
  final List<_ScheduledTimer> timers = [];

  void Function() schedule(Duration delay, void Function() callback) {
    final timer = _ScheduledTimer(now.add(delay), callback);
    timers.add(timer);
    return () => timer.canceled = true;
  }

  Future<void> advanceTo(DateTime target) async {
    now = target;
    while (true) {
      final due = timers
          .where((t) => !t.canceled && !t.dueAt.isAfter(now))
          .toList();
      if (due.isEmpty) break;
      for (final timer in due) {
        timer.canceled = true;
        timer.callback();
      }
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    }
  }
}

void main() {
  test('ChatOutboxEntry serializes scheduledFor backwards-compatibly', () {
    final legacyBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'version': ChatOutboxEntry.formatVersion,
          'entries': [
            {
              'clientMessageId': 'legacy-1',
              'channelId': 3,
              'keyVersion': 1,
              'ciphertext': base64Encode(utf8.encode('plain')),
              'writtenAt': '2026-12-25T12:00:00.000Z',
              'state': 'queued',
            },
          ],
        }),
      ),
    );
    final decodedLegacy = ChatOutboxEntry.decodeList(legacyBytes);
    expect(decodedLegacy.single.scheduledFor, isNull);
    expect(decodedLegacy.single.isScheduled, isFalse);

    final target = DateTime.utc(2026, 12, 26, 8, 0);
    final withSchedule = ChatOutboxEntry(
      clientMessageId: 'scheduled-1',
      channelId: 3,
      keyVersion: 1,
      ciphertext: Uint8List.fromList(utf8.encode('morning')),
      writtenAt: DateTime.utc(2026, 12, 25, 19, 0),
      scheduledFor: target,
    );
    final roundTripped = ChatOutboxEntry.decodeList(
      ChatOutboxEntry.encodeList([withSchedule]),
    ).single;
    expect(roundTripped.scheduledFor, target);
    expect(roundTripped.isScheduled, isTrue);
    expect(roundTripped.copyWith(clearScheduledFor: true).scheduledFor, isNull);
  });

  test(
    'scheduled entry stays local without blocking immediate sends and flushes automatically when due',
    () async {
      final storage = MemoryOutboxStorage();
      final connectionMode = ValueNotifier<ConnectionMode?>(
        ConnectionMode.local,
      );
      final keyChanges = ChangeNotifier();
      final sessionChanges = ValueNotifier<String?>('tok');
      final reconnects = StreamController<void>.broadcast();
      final clock = _FakeClockScheduler(DateTime.utc(2026, 12, 25, 14, 0));
      final posted = <(String, String)>[];
      var nextId = 500;

      final controller = ChatOutboxController(
        storage: storage,
        connectionMode: () => connectionMode.value,
        connectionChanges: connectionMode,
        keyChanges: keyChanges,
        sessionChanges: sessionChanges,
        sessionToken: () => sessionChanges.value,
        reconnects: reconnects.stream,
        ensureKeys: (_) async => true,
        currentVersion: (_) => 1,
        now: () => clock.now,
        schedule: clock.schedule,
        sealPlaintext:
            ({
              required channelId,
              required keyVersion,
              required plaintext,
              rootId,
            }) => Uint8List.fromList(plaintext),
        openCiphertext:
            ({
              required channelId,
              required keyVersion,
              required ciphertext,
              rootId,
            }) => Uint8List.fromList(ciphertext),
        postMessage:
            (
              channelId,
              keyVersion,
              ciphertext, {
              clientMessageId,
              attachmentIds,
              rootId,
            }) async {
              posted.add((clientMessageId!, utf8.decode(ciphertext)));
              return ChatMessage(
                id: nextId++,
                channelId: channelId,
                authorId: 7,
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                createdAt: clock.now,
                rootId: rootId,
              );
            },
        observeLifecycle: false,
      );
      addTearDown(() async {
        controller.dispose();
        connectionMode.dispose();
        keyChanges.dispose();
        sessionChanges.dispose();
        await reconnects.close();
      });
      controller.start();

      final scheduledFor = DateTime.utc(2026, 12, 25, 20, 0);
      final scheduledEntry = await controller.enqueueText(
        channelId: 1,
        text: 'Happy evening!',
        scheduledFor: scheduledFor,
      );
      await Future<void>.delayed(Duration.zero);

      // Stays locally in scheduled state while online!
      expect(posted, isEmpty);
      expect(controller.pendingCount, 1);
      final item = controller.itemFor(controller.entries.single);
      expect(item.state, ChatOutboxItemState.scheduled);
      expect(item.canSendNow, isTrue);
      expect(item.canEdit, isTrue);
      expect(item.statusLabel, startsWith('Scheduled for '));

      // Sending a normal immediate message in the same channel is NOT blocked.
      final immediate = await controller.enqueueText(
        channelId: 1,
        text: 'Heading out right now',
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(posted, [(immediate.clientMessageId, 'Heading out right now')]);
      expect(controller.pendingCount, 1);

      // Edit while scheduled updates text without sending early.
      expect(
        await controller.editWaiting(
          clientMessageId: scheduledEntry.clientMessageId,
          text: 'Happy evening everyone!',
        ),
        isTrue,
      );
      expect(posted.length, 1);

      // Advance clock to 20:00 -> automatic timer fires and flushes on time!
      await clock.advanceTo(scheduledFor);

      expect(controller.pendingCount, 0);
      expect(posted, [
        (immediate.clientMessageId, 'Heading out right now'),
        (scheduledEntry.clientMessageId, 'Happy evening everyone!'),
      ]);
      // On-time scheduled message gets plain "Sent" mark, not delayed/late.
      expect(controller.deliveryLabelFor(501), Errors.chatOutboxSent);
    },
  );

  test(
    'sendScheduledNow flushes immediately and cancel drops scheduled entry',
    () async {
      final storage = MemoryOutboxStorage();
      final connectionMode = ValueNotifier<ConnectionMode?>(
        ConnectionMode.local,
      );
      final keyChanges = ChangeNotifier();
      final sessionChanges = ValueNotifier<String?>('tok');
      final reconnects = StreamController<void>.broadcast();
      final clock = _FakeClockScheduler(DateTime.utc(2026, 12, 25, 10, 0));
      final posted = <String>[];

      final controller = ChatOutboxController(
        storage: storage,
        connectionMode: () => connectionMode.value,
        connectionChanges: connectionMode,
        keyChanges: keyChanges,
        sessionChanges: sessionChanges,
        sessionToken: () => sessionChanges.value,
        reconnects: reconnects.stream,
        ensureKeys: (_) async => true,
        currentVersion: (_) => 1,
        now: () => clock.now,
        schedule: clock.schedule,
        sealPlaintext:
            ({
              required channelId,
              required keyVersion,
              required plaintext,
              rootId,
            }) => Uint8List.fromList(plaintext),
        openCiphertext:
            ({
              required channelId,
              required keyVersion,
              required ciphertext,
              rootId,
            }) => Uint8List.fromList(ciphertext),
        postMessage:
            (
              channelId,
              keyVersion,
              ciphertext, {
              clientMessageId,
              attachmentIds,
              rootId,
            }) async {
              posted.add(utf8.decode(ciphertext));
              return ChatMessage(
                id: 700 + posted.length,
                channelId: channelId,
                authorId: 7,
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                createdAt: clock.now,
              );
            },
        observeLifecycle: false,
      );
      addTearDown(() async {
        controller.dispose();
        connectionMode.dispose();
        keyChanges.dispose();
        sessionChanges.dispose();
        await reconnects.close();
      });
      controller.start();

      // Schedule 10 days ahead: must NOT expire after 8 days before its target!
      final tenDaysOut = DateTime.utc(2027, 1, 4, 8, 0);
      final first = await controller.enqueueText(
        channelId: 2,
        text: 'Send me right away after all',
        scheduledFor: tenDaysOut,
      );
      final second = await controller.enqueueText(
        channelId: 2,
        text: 'Cancel me before sending',
        scheduledFor: tenDaysOut,
      );

      await clock.advanceTo(DateTime.utc(2027, 1, 2, 8, 0));
      expect(posted, isEmpty);
      expect(
        controller.entries.every((e) => e.state == ChatOutboxState.queued),
        isTrue,
      );

      expect(await controller.cancel(second.clientMessageId), isTrue);
      expect(controller.pendingCount, 1);

      expect(await controller.sendScheduledNow(first.clientMessageId), isTrue);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(posted, ['Send me right away after all']);
      expect(controller.pendingCount, 0);
    },
  );

  test(
    'offline late delivery stamps scheduledFor inside E2EE payload and labels Scheduled HH:mm · Sent HH:mm',
    () async {
      final storage = MemoryOutboxStorage();
      final connectionMode = ValueNotifier<ConnectionMode?>(
        ConnectionMode.local,
      );
      final keyChanges = ChangeNotifier();
      final sessionChanges = ValueNotifier<String?>('tok');
      final reconnects = StreamController<void>.broadcast();
      // Compose at 18:00 local, schedule for 21:00 local, offline until 07:10 next morning.
      final composedLocal = DateTime(2026, 12, 25, 18, 0);
      final scheduledLocal = DateTime(2026, 12, 25, 21, 0);
      final sentLocal = DateTime(2026, 12, 26, 7, 10);
      final clock = _FakeClockScheduler(composedLocal.toUtc());
      Uint8List? postedCiphertext;
      ChatMessage? storedMessage;

      final controller = ChatOutboxController(
        storage: storage,
        connectionMode: () => connectionMode.value,
        connectionChanges: connectionMode,
        keyChanges: keyChanges,
        sessionChanges: sessionChanges,
        sessionToken: () => sessionChanges.value,
        reconnects: reconnects.stream,
        ensureKeys: (_) async => true,
        currentVersion: (_) => 1,
        now: () => clock.now,
        schedule: clock.schedule,
        sealPlaintext:
            ({
              required channelId,
              required keyVersion,
              required plaintext,
              rootId,
            }) => Uint8List.fromList(plaintext),
        openCiphertext:
            ({
              required channelId,
              required keyVersion,
              required ciphertext,
              rootId,
            }) => Uint8List.fromList(ciphertext),
        postMessage:
            (
              channelId,
              keyVersion,
              ciphertext, {
              clientMessageId,
              attachmentIds,
              rootId,
            }) async {
              postedCiphertext = Uint8List.fromList(ciphertext);
              return storedMessage = ChatMessage(
                id: 901,
                channelId: channelId,
                authorId: 7,
                keyVersion: keyVersion,
                ciphertext: postedCiphertext,
                createdAt: clock.now,
              );
            },
        observeLifecycle: false,
      );
      addTearDown(() async {
        controller.dispose();
        connectionMode.dispose();
        keyChanges.dispose();
        sessionChanges.dispose();
        await reconnects.close();
      });
      controller.start();

      await controller.enqueueText(
        channelId: 5,
        text: 'Goodnight!',
        scheduledFor: scheduledLocal,
      );

      // Go offline before 21:00.
      connectionMode.value = ConnectionMode.offline;
      await clock.advanceTo(scheduledLocal.toUtc());
      expect(postedCiphertext, isNull);
      expect(controller.pendingCount, 1);

      // Reconnect at 07:10 the next morning.
      clock.now = sentLocal.toUtc();
      connectionMode.value = ConnectionMode.local;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.pendingCount, 0);
      expect(postedCiphertext, isNotNull);

      // Decrypted E2EE payload carries v1 JSON with text + scheduledFor so any
      // reader (and older v1 attachment-envelope parsers) reads the text cleanly.
      final decoded = decodeAttachmentMessage(postedCiphertext!);
      expect(decoded, isNotNull);
      expect(decoded!.text, 'Goodnight!');
      expect(decoded.attachments, isEmpty);
      expect(decoded.scheduledFor, scheduledLocal.toUtc());
      expect(
        ChatOutboxCodec.decodeMessagePreview(postedCiphertext!).text,
        'Goodnight!',
      );

      // Both the sender's outbox receipt and any reader's timeline item render
      // "Scheduled 21:00 · Sent 07:10".
      expect(controller.deliveryLabelFor(901), 'Scheduled 21:00 · Sent 07:10');

      final timelineEntry = ChatTimelineMessage(
        message: storedMessage!,
        state: ChatMessageState.ready,
        text: decoded.text,
        scheduledFor: decoded.scheduledFor,
      );
      final renderedItem = ChatController.itemFor(
        timelineEntry,
        (_) => 'Carol',
      );
      expect(renderedItem.body, 'Goodnight!');
      expect(renderedItem.deliveryLabel, 'Scheduled 21:00 · Sent 07:10');
    },
  );
}
