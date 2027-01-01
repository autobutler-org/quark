import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';

const _due = AppNotification(
  type: NotificationType.backupDue,
  link: '/admin/storage',
);

/// #2493: the account's notifications and its per-type switches.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<FileEvent> events;
  late ValueNotifier<String?> session;
  late List<AppNotification> served;
  DateTime? servedRefreshAt;
  late Set<String> storedDisabled;
  late int listCalls;
  late NotificationQuietHours storedQuietHours;
  late List<int?> dismissedFeedIds;
  Object? listError;
  Object? readError;
  Object? saveError;
  final built = <NotificationsController>[];

  NotificationsController build({
    Future<List<AppNotification>> Function()? listNotifications,
    Future<Set<String>> Function()? readDisabled,
    Future<NotificationQuietHours> Function()? readQuietHours,
    DateTime Function()? clock,
    int Function()? utcOffsetMinutes,
  }) {
    final controller = NotificationsController(
      listNotifications: () async {
        if (listNotifications != null) {
          return NotificationList(await listNotifications());
        }
        listCalls++;
        if (listError != null) throw listError!;
        return NotificationList(served, refreshAt: servedRefreshAt);
      },
      readDisabled:
          readDisabled ??
          () async {
            if (readError != null) throw readError!;
            return {...storedDisabled};
          },
      readQuietHours:
          readQuietHours ??
          () async {
            if (readError != null) throw readError!;
            return storedQuietHours;
          },
      saveEnabled: (type, enabled) async {
        if (saveError != null) throw saveError!;
        enabled
            ? storedDisabled.remove(type.wire)
            : storedDisabled.add(type.wire);
        return {...storedDisabled};
      },
      saveGroupEnabled: (types, enabled) async {
        if (saveError != null) throw saveError!;
        final wires = {for (final t in types) t.wire};
        enabled
            ? storedDisabled.removeAll(wires)
            : storedDisabled.addAll(wires);
        return {...storedDisabled};
      },
      saveQuietHours: (hours) async {
        if (saveError != null) throw saveError!;
        storedQuietHours = hours;
        return hours;
      },
      dismissFeedNotifications: ({feedId}) async {
        dismissedFeedIds.add(feedId);
      },
      events: () => events.stream,
      session: () => session,
      clock: clock ?? DateTime.now,
      utcOffsetMinutes: utcOffsetMinutes ?? () => 0,
    );
    built.add(controller);
    return controller;
  }

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    session = ValueNotifier(null);
    served = [];
    storedDisabled = {};
    storedQuietHours = const NotificationQuietHours();
    dismissedFeedIds = [];
    listCalls = 0;
    servedRefreshAt = null;
    listError = null;
    readError = null;
    saveError = null;
  });

  tearDown(() async {
    for (final controller in built) {
      controller.dispose();
    }
    built.clear();
    await events.close();
  });

  test('hydrates quiet hours automatically on start when signed in', () async {
    storedQuietHours = const NotificationQuietHours(
      enabled: true,
      startMinute: 22 * 60,
      endMinute: 7 * 60,
    );
    session.value = 'token';
    final controller = build()..start();
    await pumpEventQueue();
    expect(controller.preferencesLoaded, isTrue);
    expect(controller.quietHours.enabled, isTrue);
  });

  test('loads on sign-in and forgets everything on sign-out', () async {
    served = [_due];
    storedDisabled = {'backup_stale'};
    session.value = 'token';
    final controller = build()..start();
    expect(controller.isSignedIn, isTrue);
    expect(controller.hasLoaded, isFalse);
    await pumpEventQueue();
    expect(listCalls, 1, reason: 'already signed in at start');
    expect(controller.notifications, [_due]);
    expect(controller.hasLoaded, isTrue);
    await controller.loadPreferences();
    expect(controller.isEnabled(NotificationType.backupStale), isFalse);

    session.value = null;
    expect(controller.isSignedIn, isFalse);
    expect(controller.notifications, isEmpty);
    expect(controller.hasLoaded, isFalse);
    expect(controller.preferencesLoaded, isFalse);
    expect(controller.isEnabled(NotificationType.backupStale), isTrue);

    session.value = 'other';
    await pumpEventQueue();
    expect(listCalls, 2);
    expect(controller.notifications, [_due]);
  });

  test('does not load while signed out', () async {
    final controller = build()..start();
    events.add(const FileEvent(kind: 'backup_completed', path: ''));
    await pumpEventQueue();
    expect(listCalls, 0);
    expect(controller.isSignedIn, isFalse);
  });

  test('fetches again when a backup completes', () async {
    served = [_due];
    session.value = 'token';
    final controller = build()..start();
    await pumpEventQueue();
    expect(controller.notifications, [_due]);

    served = [];
    events.add(const FileEvent(kind: 'backup_completed', path: ''));
    await pumpEventQueue();
    expect(listCalls, 2);
    expect(controller.notifications, isEmpty);

    events.add(const FileEvent(kind: 'upload', path: 'a.txt'));
    await pumpEventQueue();
    expect(listCalls, 2, reason: 'an upload changes no notification');

    for (final kind in [
      'account_changed',
      'feed_synced',
      'feed_state_changed',
      'calendar_changed',
      'resync',
    ]) {
      events.add(FileEvent(kind: kind, path: ''));
    }
    await pumpEventQueue();
    expect(listCalls, 7);
  });

  testWidgets('fetches again at refreshAt and ticks while a calendar '
      'reminder is listed (#4843)', (tester) async {
    final start = DateTime.utc(2026, 3, 8, 12);
    var elapsed = Duration.zero;
    Future<void> advance(Duration d) async {
      elapsed += d;
      await tester.pump(d);
    }

    final dentist = AppNotification(
      type: NotificationType.calendarReminder,
      link: '/calendar?date=2026-03-08',
      eventId: 12,
      eventTitle: 'Dentist',
      startsAt: start.add(const Duration(minutes: 15)),
    );
    served = [dentist];
    servedRefreshAt = start.add(const Duration(minutes: 15));
    session.value = 'token';
    final controller = build(clock: () => start.add(elapsed))..start();
    var notified = 0;
    controller.addListener(() => notified++);
    await tester.pump();
    expect(listCalls, 1);
    expect(controller.now, start);

    // The copy is brought up to date every minute, with no fetch.
    notified = 0;
    await advance(const Duration(minutes: 1));
    expect(notified, 1);
    expect(listCalls, 1);

    // When the dentist starts, the reminder stops being due: ask again.
    served = [];
    servedRefreshAt = start.add(const Duration(days: 1));
    await advance(const Duration(minutes: 14));
    expect(listCalls, 2);
    expect(controller.notifications, isEmpty);

    // With no reminder listed, nothing ticks.
    notified = 0;
    await advance(const Duration(minutes: 5));
    expect(notified, 0);

    // A refreshAt already passed by this clock waits a little, so a clock
    // ahead of the Quark's cannot fetch in a loop.
    servedRefreshAt = start;
    await controller.load();
    expect(listCalls, 3);
    await advance(const Duration(seconds: 14));
    expect(listCalls, 3);
    await advance(const Duration(seconds: 1));
    expect(listCalls, 4);

    // Signing out stops the timers.
    session.value = null;
    await advance(const Duration(days: 2));
    expect(listCalls, 4);
  });

  test('fetches again when a drive changes or a camera import completes '
      '(#4186)', () async {
    session.value = 'token';
    build().start();
    await pumpEventQueue();
    expect(listCalls, 1);

    events.add(const FileEvent(kind: 'devices_changed', path: ''));
    await pumpEventQueue();
    expect(listCalls, 2, reason: 'a card plugged in is offered at once');

    events.add(
      const FileEvent(
        kind: 'job_completed',
        path: '',
        data: {'kind': 'video-transcode'},
      ),
    );
    await pumpEventQueue();
    expect(listCalls, 2, reason: 'a transcode changes no notification');

    events.add(
      const FileEvent(
        kind: 'job_completed',
        path: '',
        data: {'kind': 'camera-import'},
      ),
    );
    await pumpEventQueue();
    expect(listCalls, 3, reason: 'an imported card is no longer offered');
  });

  test('fetches again when the app comes back to the foreground', () async {
    session.value = 'token';
    build().start();
    await pumpEventQueue();
    expect(listCalls, 1);

    // The states an app passes through on its way to the background and
    // back; the listener only counts a resume that follows them in order.
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
    }
    await pumpEventQueue();
    expect(listCalls, 2);
  });

  test('a failed first load carries copy from Errors', () async {
    listError = const ApiException(500);
    final controller = build();
    await controller.load();
    expect(
      controller.error,
      Errors.message(const ApiException(500), 'load your notifications'),
    );
    expect(controller.hasLoaded, isFalse);
  });

  test('a failed refresh keeps the list already shown', () async {
    served = [_due];
    final controller = build();
    await controller.load();
    listError = const ApiException(500);
    await controller.load();
    expect(controller.notifications, [_due]);
    expect(controller.hasLoaded, isTrue);
    expect(controller.error, isNotNull);

    listError = null;
    await controller.load();
    expect(controller.error, isNull);
  });

  test('a slower, older answer is dropped', () async {
    final answers = <Completer<List<AppNotification>>>[];
    final controller = build(
      listNotifications: () {
        final answer = Completer<List<AppNotification>>();
        answers.add(answer);
        return answer.future;
      },
    );
    final first = controller.load();
    final second = controller.load();
    answers[1].complete(const []);
    await second;
    answers[0].complete(const [_due]);
    await first;
    expect(controller.notifications, isEmpty);
  });

  test('an answer for the previous session is dropped', () async {
    final answer = Completer<List<AppNotification>>();
    final preferences = Completer<Set<String>>();
    session.value = 'token';
    final controller = build(
      listNotifications: () => answer.future,
      readDisabled: () => preferences.future,
    )..start();
    final reading = controller.loadPreferences();
    session.value = null;
    answer.complete(const [_due]);
    preferences.complete({'backup_due'});
    await reading;
    await pumpEventQueue();
    expect(controller.notifications, isEmpty);
    expect(controller.preferencesLoaded, isFalse);
    expect(controller.isEnabled(NotificationType.backupDue), isTrue);
  });

  test('turning a type off saves it and fetches the list again', () async {
    served = [_due];
    final controller = build();
    await controller.load();
    await controller.loadPreferences();
    expect(controller.preferencesLoaded, isTrue);
    expect(controller.isEnabled(NotificationType.backupDue), isTrue);

    served = [];
    final saving = controller.setEnabled(NotificationType.backupDue, false);
    expect(controller.isEnabled(NotificationType.backupDue), isFalse);
    expect(controller.isSaving, isTrue, reason: 'flips before the answer');
    await saving;
    expect(controller.isSaving, isFalse);
    expect(storedDisabled, {'backup_due'});
    expect(controller.isEnabled(NotificationType.backupDue), isFalse);
    expect(controller.isEnabled(NotificationType.backupStale), isTrue);
    expect(controller.preferencesError, isNull);
    expect(listCalls, 2);
    expect(controller.notifications, isEmpty);

    await controller.setEnabled(NotificationType.backupDue, true);
    expect(storedDisabled, isEmpty);
    expect(controller.isEnabled(NotificationType.backupDue), isTrue);
  });

  test('a refused save flips the switch back with copy from Errors', () async {
    final controller = build();
    await controller.loadPreferences();
    saveError = const ApiException(400);
    await controller.setEnabled(NotificationType.backupStale, false);
    expect(controller.isEnabled(NotificationType.backupStale), isTrue);
    expect(controller.isSaving, isFalse);
    expect(
      controller.preferencesError,
      Errors.message(const ApiException(400), 'save the setting'),
    );
    expect(listCalls, 0, reason: 'nothing changed, so nothing to fetch');
  });

  test('a failed preferences read carries copy from Errors', () async {
    readError = const ApiException(500);
    final controller = build();
    await controller.loadPreferences();
    expect(controller.preferencesLoaded, isFalse);
    expect(
      controller.preferencesError,
      Errors.message(
        const ApiException(500),
        'load your notification settings',
      ),
    );

    readError = null;
    await controller.loadPreferences();
    expect(controller.preferencesLoaded, isTrue);
    expect(controller.preferencesError, isNull);
  });

  test(
    'saves quiet hours, rolls back on error, and dismisses feed notifications',
    () async {
      session.value = 'token';
      served = const [
        AppNotification(
          type: NotificationType.feedNewEntries,
          link: '/feeds?feedId=9',
          entryCount: 3,
          feedCount: 1,
          feedId: 9,
          feedName: 'Blog',
        ),
      ];
      final controller = build()..start();
      await pumpEventQueue();
      await controller.loadPreferences();
      expect(controller.quietHours.enabled, isFalse);

      const nextQuiet = NotificationQuietHours(
        enabled: true,
        startMinute: 1320,
        endMinute: 420,
        utcOffsetMinutes: -300,
      );
      await controller.setQuietHours(nextQuiet);
      expect(controller.quietHours, nextQuiet);
      expect(storedQuietHours, nextQuiet);
      expect(listCalls, 2);

      saveError = const ApiException(400);
      await controller.setQuietHours(
        nextQuiet.copyWith(startMinute: 60, endMinute: 120),
      );
      expect(controller.quietHours, nextQuiet);
      expect(
        controller.preferencesError,
        Errors.message(const ApiException(400), 'save quiet hours'),
      );

      served = [];
      await controller.dismissFeedNotifications(feedId: 9);
      expect(dismissedFeedIds, [9]);
      expect(controller.notifications, isEmpty);
    },
  );

  test('setGroupEnabled toggles all backup types atomically and rolls back '
      'on error', () async {
    final controller = build();
    await controller.loadPreferences();
    expect(controller.isGroupEnabled(NotificationType.backupTypes), isTrue);

    await controller.setGroupEnabled(NotificationType.backupTypes, false);
    expect(controller.isGroupEnabled(NotificationType.backupTypes), isFalse);
    expect(
      storedDisabled,
      equals({for (final t in NotificationType.backupTypes) t.wire}),
    );

    saveError = const ApiException(500);
    await controller.setGroupEnabled(NotificationType.backupTypes, true);
    expect(controller.isGroupEnabled(NotificationType.backupTypes), isFalse);
    expect(controller.preferencesError, isNotNull);

    saveError = null;
    await controller.setGroupEnabled(NotificationType.backupTypes, true);
    expect(controller.isGroupEnabled(NotificationType.backupTypes), isTrue);
    expect(storedDisabled, isEmpty);
  });

  test('auto-refreshes quiet hours UTC offset across DST/timezone changes on '
      'load and resume', () async {
    var currentOffset = -420;
    storedQuietHours = const NotificationQuietHours(
      enabled: true,
      startMinute: 22 * 60,
      endMinute: 7 * 60,
      utcOffsetMinutes: -480,
    );
    session.value = 'token';
    final controller = build(utcOffsetMinutes: () => currentOffset)..start();
    await pumpEventQueue();
    expect(controller.quietHours.utcOffsetMinutes, -420);
    expect(storedQuietHours.utcOffsetMinutes, -420);

    // DST shift occurs while in the background; resuming refreshes the offset.
    currentOffset = -300;
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
    }
    await pumpEventQueue();
    expect(controller.quietHours.utcOffsetMinutes, -300);
    expect(storedQuietHours.utcOffsetMinutes, -300);
  });

  test('backup_key_confirmed event refetches notifications', () async {
    session.value = 'token';
    served = const [
      AppNotification(
        type: NotificationType.backupKeyUnconfirmed,
        link: '/settings/storage',
      ),
    ];
    final controller = build()..start();
    await pumpEventQueue();
    expect(controller.notifications, hasLength(1));

    served = const [];
    events.add(const FileEvent(kind: 'backup_key_confirmed', path: ''));
    await pumpEventQueue();
    expect(controller.notifications, isEmpty);
  });
}
