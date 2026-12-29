/// Pure-Dart unit tests for `ChatRemindersController` (#5500): runs without
/// `WidgetsFlutterBinding.ensureInitialized()` to verify the constructor
/// platform-channel guardrail, checks non-overlapping `LocalAlerts` IDs,
/// privacy-preserving notification copy, cross-platform in-app due timers,
/// dismissal/cancellation, and sign-out / host-forget cleanup.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/services/chat_reminders_store.dart';
import 'package:quark/services/local_alerts.dart';

class _TimerEntry {
  _TimerEntry(this.dueAt, this.callback);

  final DateTime dueAt;
  final void Function() callback;
  bool canceled = false;
}

class _FakeClock {
  _FakeClock(this.now);

  DateTime now;
  final List<_TimerEntry> timers = [];

  void Function() schedule(Duration delay, void Function() callback) {
    final entry = _TimerEntry(now.add(delay), callback);
    timers.add(entry);
    return () => entry.canceled = true;
  }

  void advanceTo(DateTime target) {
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
    }
  }
}

void main() {
  test(
    'constructor touches no platform channels and alert IDs stay in dedicated 32-bit range',
    () {
      // Instantiating with default arguments in pure-Dart `test(...)` (no
      // Flutter binding initialized!) must succeed cleanly.
      final defaultController = ChatRemindersController(
        observeLifecycle: false,
      );
      defaultController.dispose();

      // Verify ID range [2_100_000_000, 2_140_000_000) never overlaps Calendar
      // (< 1_000_000_000), Morning Summary (1_000_000_000 + yyyymmdd), or Chat
      // message alerts (1_100_000_000 .. 2_099_999_999), and fits signed int32.
      const int32Max = 0x7fffffff;
      const chatAlertsCeiling = ChatAlertsController.idBase + 1000000000;
      expect(
        ChatRemindersController.alertIdBase,
        greaterThanOrEqualTo(chatAlertsCeiling),
      );
      expect(
        ChatRemindersController.alertIdBase,
        greaterThan(MorningSummaryController.idBase + 99999999),
      );
      for (var msgId = 1; msgId <= 250; msgId++) {
        final id = ChatRemindersController.alertIdFor(
          host: 'https://quark.local',
          accountId: 7,
          channelId: 3,
          messageId: msgId,
        );
        expect(id, greaterThanOrEqualTo(ChatRemindersController.alertIdBase));
        expect(
          id,
          lessThan(
            ChatRemindersController.alertIdBase +
                ChatRemindersController.alertIdSpan,
          ),
        );
        expect(id, lessThanOrEqualTo(int32Max));
      }
    },
  );

  test(
    'schedules privacy-preserving LocalAlert, surfaces dueReminders on timer, and wipes on sign-out',
    () async {
      final kv = MemoryRemindersKeyValue();
      final store = ChatRemindersStore(storage: kv);
      final clock = _FakeClock(DateTime.utc(2026, 12, 25, 15, 0));
      final host = ValueNotifier<String?>('https://quark.local');
      final accountId = ValueNotifier<int?>(7);
      final token = ValueNotifier<String?>('session-1');
      final scopeChanges = Listenable.merge([host, accountId, token]);

      var permissionRequested = 0;
      var allowed = false;
      final scheduledAlerts = <LocalAlert>[];
      final canceledAlertIds = <int>[];

      // The shared controller asks, so the rest of the app hears the answer.
      final permission = LocalAlertsPermissionController(
        isSupported: () => true,
        areAllowed: () async => allowed,
        askPermission: () async {
          permissionRequested++;
          return allowed = true;
        },
        loadAsked: () async => false,
        saveAsked: () async {},
      );
      addTearDown(permission.dispose);

      final controller = ChatRemindersController(
        store: store,
        activeHost: () => host.value,
        accountId: () => accountId.value,
        sessionToken: () => token.value,
        scopeChanges: scopeChanges,
        isAlertsSupported: () => true,
        areAlertsAllowed: () async => allowed,
        permission: permission,
        scheduleAlert: (alert) async => scheduledAlerts.add(alert),
        cancelAlert: (id) async => canceledAlertIds.add(id),
        now: () => clock.now,
        scheduleTimer: clock.schedule,
        observeLifecycle: false,
      );
      addTearDown(() {
        controller.dispose();
        host.dispose();
        accountId.dispose();
        token.dispose();
      });

      await controller.start();
      expect(controller.reminders, isEmpty);

      // Rejects past reminder times.
      await expectLater(
        () => controller.setReminder(
          channelId: 12,
          messageId: 45,
          remindAt: clock.now.subtract(const Duration(minutes: 1)),
        ),
        throwsArgumentError,
      );

      final due30 = clock.now.add(const Duration(minutes: 30));
      final due120 = clock.now.add(const Duration(hours: 2));
      final r1 = await controller.setReminder(
        channelId: 12,
        messageId: 45,
        remindAt: due30,
      );
      final r2 = await controller.setReminder(
        channelId: 12,
        messageId: 88,
        rootId: 40,
        remindAt: due120,
      );

      expect(permissionRequested, 1);
      expect(controller.hasReminder(12, 45), isTrue);
      expect(controller.hasReminder(12, 88), isTrue);
      expect(controller.dueReminders, isEmpty);
      expect(controller.upcomingReminders, [r1, r2]);

      // Verify zero plaintext in LocalAlert title, body, and link.
      expect(scheduledAlerts.length, 2);
      expect(scheduledAlerts.first.title, 'Chat reminder');
      expect(
        scheduledAlerts.first.body,
        'Open Quark to view the message you asked to come back to',
      );
      expect(
        scheduledAlerts.first.link,
        'quark://app/chat?channel=12&message=45',
      );
      expect(
        scheduledAlerts.last.link,
        'quark://app/chat?channel=12&branch=40&message=88',
      );

      // Advance clock by 30 minutes -> in-app timer fires and r1 becomes due.
      var notifications = 0;
      controller.addListener(() => notifications++);
      clock.advanceTo(due30);
      expect(notifications, greaterThan(0));
      expect(controller.dueReminders, [r1]);
      expect(controller.upcomingReminders, [r2]);

      // Dismiss r1 -> removes from store and cancels its LocalAlert.
      expect(await controller.dismiss(r1.id), isTrue);
      expect(controller.hasReminder(12, 45), isFalse);
      expect(controller.dueReminders, isEmpty);
      expect(canceledAlertIds, [scheduledAlerts.first.id]);

      // Sign out -> cancels remaining scheduled LocalAlerts and wipes store.
      token.value = null;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.reminders, isEmpty);
      expect(canceledAlertIds, [
        scheduledAlerts.first.id,
        scheduledAlerts.last.id,
      ]);
      expect(await store.read('https://quark.local', 7), isEmpty);
    },
  );

  test(
    'works on web/desktop where LocalAlerts is unsupported and wipes on forgetHost',
    () async {
      final kv = MemoryRemindersKeyValue();
      final store = ChatRemindersStore(storage: kv);
      final clock = _FakeClock(DateTime.utc(2026, 12, 25, 9, 0));
      final scopeChanges = ChangeNotifier();

      final controller = ChatRemindersController(
        store: store,
        activeHost: () => 'https://desk.quark.local',
        accountId: () => 3,
        sessionToken: () => 'tok-desk',
        scopeChanges: scopeChanges,
        isAlertsSupported: () => false,
        now: () => clock.now,
        scheduleTimer: clock.schedule,
        observeLifecycle: false,
      );
      addTearDown(() {
        controller.dispose();
        scopeChanges.dispose();
      });

      await controller.start();
      final target = clock.now.add(const Duration(minutes: 30));
      final reminder = await controller.setReminder(
        channelId: 4,
        messageId: 101,
        remindAt: target,
      );
      expect(controller.dueReminders, isEmpty);

      clock.advanceTo(target);
      expect(controller.dueReminders, [reminder]);

      await controller.forgetHost('https://desk.quark.local/');
      expect(controller.reminders, isEmpty);
      expect(await store.read('https://desk.quark.local', 3), isEmpty);
    },
  );
}
