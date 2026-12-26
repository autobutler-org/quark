import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/followed_calendars_controller.dart';
import 'package:quark/controllers/phone_calendar_sync_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_link.dart';
import 'package:quark/models/calendar_sync_delta.dart';
import 'package:quark/models/followed_calendar.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/services/phone_calendar_ledger_store.dart';
import 'package:quark/services/phone_calendar_sync_engine.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/calendar_sync_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_followed_calendars.dart';
import '../../support/fake_new_event_reminders.dart';

/// The calendar sync dialog (#1151, #4872): the calendar link's state, making
/// and turning it off behind a question, the download and import buttons, the
/// plain words they are named in (#5457), and the sentence when the link
/// cannot load.
void main() {
  const url = 'https://quark.local$apiBasePath/calendar/ical?calendarKey=a.b';
  late List<String> calls;
  setUp(() => calls = []);

  Future<void> pump(
    WidgetTester tester,
    Future<CalendarLink> Function() load,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: CalendarSyncDialog(
            calendar: CalendarController(
              listEvents: (_, _) async => const [],
              loadCalendarLink: load,
              makeCalendarLink: () async {
                calls.add('make');
                return const CalendarLink(enabled: true, url: url);
              },
              turnOffCalendarLink: () async => calls.add('off'),
              canListPeople: () => false,
              newEventReminders: fakeNewEventReminders(),
              followed: noFollowedCalendars(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('with no link it gets one on request and shows it to copy', (
    tester,
  ) async {
    await pump(tester, () async => const CalendarLink());
    expect(find.byKey(const ValueKey('calendar_link_copy')), findsNothing);
    expect(find.byKey(const ValueKey('calendar_import_ics')), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_download_ics')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('calendar_link_get')));
    await tester.pump();
    expect(calls, ['make']);
    expect(find.text(url), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_link_copy')), findsOneWidget);
    expect(find.text('Never used'), findsOneWidget);
  });

  testWidgets('says calendar link and calendar file, never the format', (
    tester,
  ) async {
    await pump(tester, () async => const CalendarLink());
    expect(find.text('Calendar link'), findsOneWidget);
    expect(find.text('Subscribe'), findsNothing);
    expect(find.text('Download calendar file'), findsOneWidget);
    expect(find.text('Import calendar file'), findsOneWidget);

    // The words #4806 keeps out of the interface. "Subscription" survives only
    // inside Apple Calendar's own menu name.
    // cspell:ignore webcal
    final jargon = RegExp(
      r'\.ics|iCal|\bICS\b|CalDAV|RRULE|webcal|\bfeed\b',
      caseSensitive: false,
    );
    final said = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '');
    expect(said.where(jargon.hasMatch), isEmpty);
    expect(
      said.where((text) => text.contains('brought up to date')),
      hasLength(1),
    );
  });

  testWidgets('an old link that stopped is replaced on opening', (
    tester,
  ) async {
    await pump(tester, () async => const CalendarLink(changed: true));
    expect(calls, ['make']);
    expect(
      find.text('Your calendar link changed. Copy the new one.'),
      findsOneWidget,
    );
    expect(find.text(url), findsOneWidget);
  });

  testWidgets('a new link and turning off each ask first', (tester) async {
    await pump(tester, () async => const CalendarLink(enabled: true));
    expect(find.textContaining('Your calendar link is on.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('calendar_link_new')));
    await tester.pumpAndSettle();
    expect(find.textContaining('stops working right away'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('calendar_link_new_dialog_cancel')),
    );
    await tester.pumpAndSettle();
    expect(calls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('calendar_link_new')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('calendar_link_new_dialog_confirm')),
    );
    await tester.pumpAndSettle();
    expect(calls, ['make']);
    expect(find.text(url), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('calendar_link_turn_off')),
    );
    await tester.tap(find.byKey(const ValueKey('calendar_link_turn_off')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('calendar_link_turn_off_dialog_confirm')),
    );
    await tester.pumpAndSettle();
    expect(calls, ['make', 'off']);
    expect(find.text(url), findsNothing);
    expect(find.byKey(const ValueKey('calendar_link_get')), findsOneWidget);
  });

  testWidgets('a link that fails to load says so', (tester) async {
    const error = ApiException(500, 'load the calendar link');
    await pump(tester, () async => throw error);
    expect(find.byKey(const ValueKey('calendar_link_get')), findsNothing);
    expect(
      find.text(Errors.message(error, 'load the calendar link')),
      findsOneWidget,
    );
  });

  group('calendars you follow (#4885)', () {
    late List<FollowedCalendar> calendars;
    late List<String> calls;

    Future<FollowedCalendarsController> pumpFollowed(
      WidgetTester tester, {
      Object? refuse,
    }) async {
      calls = [];
      calendars = [
        const FollowedCalendar(id: 3, name: 'School terms', colorIndex: 2),
      ];
      final followed = FollowedCalendarsController(
        listFollowed: () async => calendars,
        loadMySettings: () async => const {},
        updateMySettings: (change) async {
          final saved = change(const {});
          calls.add('settings $saved');
          return saved;
        },
        followCalendar: (link, name, {colorIndex = 0}) async {
          calls.add('follow $link "$name"');
          if (refuse != null) throw refuse;
          return const FollowedCalendar(id: 4, name: 'Swim club');
        },
        unfollowCalendar: (id) async => calls.add('unfollow $id'),
      );
      await followed.load();
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: CalendarSyncDialog(
              calendar: CalendarController(
                listEvents: (_, _) async => const [],
                loadCalendarLink: () async => const CalendarLink(),
                canListPeople: () => false,
                newEventReminders: fakeNewEventReminders(),
                followed: followed,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return followed;
    }

    testWidgets('a Quark that cannot follow calendars leaves them out', (
      tester,
    ) async {
      final followed = FollowedCalendarsController(
        listFollowed: () async => throw const ApiException(404),
        loadMySettings: () async => const {},
      );
      await followed.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: CalendarSyncDialog(
              calendar: CalendarController(
                listEvents: (_, _) async => const [],
                loadCalendarLink: () async => const CalendarLink(),
                canListPeople: () => false,
                newEventReminders: fakeNewEventReminders(),
                followed: followed,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('calendar_import_ics')), findsOneWidget);
      expect(find.text('Calendars you follow'), findsNothing);
      expect(find.byType(CalendarFollowForm), findsNothing);
    });

    testWidgets('lists them, and the switch hides one for this account', (
      tester,
    ) async {
      final followed = await pumpFollowed(tester);
      expect(find.text('Calendars you follow'), findsOneWidget);
      expect(find.text('School terms'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('followed_calendar_visible_3')),
      );
      await tester.pump();
      expect(followed.isHidden(3), isTrue);
      expect(calls, ['settings {hiddenCalendars: [3]}']);
    });

    testWidgets('following one adds its row and empties the form', (
      tester,
    ) async {
      await pumpFollowed(tester);
      final link = find.byKey(const ValueKey('calendar_follow_link'));
      await tester.ensureVisible(link);
      await tester.enterText(link, 'https://club.example/swim');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('calendar_follow_submit')));
      await tester.pumpAndSettle();
      expect(calls, ['follow https://club.example/swim ""']);
      expect(find.text('Swim club'), findsOneWidget);
      expect(tester.widget<TextField>(link).controller?.text ?? '', isEmpty);
    });

    testWidgets('a refusal is said in plain words', (tester) async {
      await pumpFollowed(
        tester,
        refuse: const FollowCalendarRefused(400, FollowRefusal.homeNetwork),
      );
      final link = find.byKey(const ValueKey('calendar_follow_link'));
      await tester.ensureVisible(link);
      await tester.enterText(link, 'http://192.168.1.4/cal');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('calendar_follow_submit')));
      await tester.pumpAndSettle();
      expect(
        find.text(Errors.followRefused(FollowRefusal.homeNetwork)),
        findsOneWidget,
      );
    });

    testWidgets('Stop following confirms that its events go', (tester) async {
      await pumpFollowed(tester);
      await tester.tap(find.byKey(const ValueKey('followed_calendar_menu_3')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('followed_calendar_remove_3')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Stop following School terms?'), findsOneWidget);
      expect(
        find.text('Its events are removed from the calendar for everyone.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('stop_following_confirm')));
      await tester.pumpAndSettle();
      expect(calls, ['unfollow 3']);
      expect(find.text('School terms'), findsNothing);
    });
  });

  group('phone calendar two-way sync (#5485)', () {
    final fixedNow = DateTime.utc(2026, 12, 25, 10);

    PhoneCalendarSyncController buildPhoneSync({
      required _DialogFakePhoneCalendar phone,
      required List<CalendarEvent> remoteEvents,
      required List<int> deletedIds,
    }) {
      final store = InMemoryPhoneCalendarLedgerStore();
      final engine = PhoneCalendarSyncEngine(
        phoneCalendar: phone,
        ledgerStore: store,
        clock: () => fixedNow,
        remote: PhoneCalendarRemoteApi(
          fetchSyncDelta:
              ({
                String? cursor,
                int? sinceSyncVersion,
                bool includeEveryone = false,
                bool includePrivate = false,
              }) async => CalendarSyncDelta(
                cursor: 'cur-$includeEveryone-$includePrivate',
                reset: true,
                events: [
                  for (final e in remoteEvents)
                    if ((!e.isPrivate || includePrivate) &&
                        (includeEveryone || e.forMe))
                      e,
                ],
              ),
          createEvent: (e, {String? clientUid}) async => e,
          updateEvent: (e, {int? expectedSyncVersion}) async => e,
          deleteEvent: (id, {int? expectedSyncVersion}) async {
            deletedIds.add(id);
            remoteEvents.removeWhere((e) => e.id == id);
          },
          restoreEvent: (id) async =>
              remoteEvents.firstWhere((e) => e.id == id),
        ),
      );
      return PhoneCalendarSyncController(
        engine: engine,
        phoneCalendar: phone,
        ledgerStore: store,
        currentScope: () => (
          host: 'https://quark.local',
          accountKey: 'maya',
          calendarTitle: 'Quark',
        ),
        serverEvents: () => const Stream<FileEvent>.empty(),
        session: () => ValueNotifier<String?>('tok'),
        clock: () => fixedNow,
      );
    }

    Future<void> pumpWithPhoneSync(
      WidgetTester tester,
      PhoneCalendarSyncController phoneSync, {
      Size size = const Size(800, 1000),
      double textScale = 1.0,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: CalendarSyncDialog(
              calendar: CalendarController(
                listEvents: (_, _) async => const [],
                loadCalendarLink: () async => const CalendarLink(),
                canListPeople: () => false,
                newEventReminders: fakeNewEventReminders(),
                followed: noFollowedCalendars(),
              ),
              phoneSync: phoneSync,
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('hides Phone calendar section when platform is unsupported', (
      tester,
    ) async {
      final phone = _DialogFakePhoneCalendar(isSupported: false);
      final phoneSync = buildPhoneSync(
        phone: phone,
        remoteEvents: [],
        deletedIds: [],
      );
      addTearDown(phoneSync.dispose);

      await pumpWithPhoneSync(tester, phoneSync);
      expect(
        find.byKey(const ValueKey('phone_calendar_sync_section')),
        findsNothing,
      );
    });

    testWidgets(
      'enables sync, runs Sync now, toggles scopes, and uses plain household language without jargon',
      (tester) async {
        final phone = _DialogFakePhoneCalendar();
        final phoneSync = buildPhoneSync(
          phone: phone,
          remoteEvents: [
            CalendarEvent(
              id: 1,
              title: 'Dentist',
              start: DateTime.utc(2027, 1, 2, 10),
              end: DateTime.utc(2027, 1, 2, 11),
              forMe: true,
              syncVersion: 1,
            ),
          ],
          deletedIds: [],
        );
        addTearDown(phoneSync.dispose);
        await phoneSync.load();

        await pumpWithPhoneSync(
          tester,
          phoneSync,
          size: const Size(360, 640),
          textScale: 1.5,
        );
        expect(find.text('Phone calendar'), findsOneWidget);
        expect(find.text("Sync with this phone's calendar"), findsOneWidget);

        final syncToggle = find.byKey(
          const ValueKey('phone_calendar_sync_toggle'),
        );
        await tester.ensureVisible(syncToggle);
        await tester.tap(syncToggle);
        await tester.pumpAndSettle();

        expect(phoneSync.isEnabled, isTrue);
        expect(
          find.byKey(const ValueKey('phone_calendar_sync_now')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('phone_calendar_include_household')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('phone_calendar_include_private')),
          findsOneWidget,
        );

        // Verify zero forbidden protocol/format acronyms appear anywhere!
        final forbidden = RegExp(
          r'CalDAV|\bICS\b|iCal|RRULE|EventKit|CalendarContract',
          caseSensitive: false,
        );
        final allText = tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '');
        expect(allText.where(forbidden.hasMatch), isEmpty);

        final syncNow = find.byKey(const ValueKey('phone_calendar_sync_now'));
        await tester.ensureVisible(syncNow);
        await tester.tap(syncNow);
        await tester.pumpAndSettle();
        expect(find.text('Synced just now'), findsOneWidget);

        final householdToggle = find.byKey(
          const ValueKey('phone_calendar_include_household'),
        );
        await tester.ensureVisible(householdToggle);
        await tester.tap(householdToggle);
        await tester.pumpAndSettle();
        expect(phoneSync.includeHouseholdEvents, isFalse);
      },
    );

    testWidgets(
      'prompts for iCloud confirmation before turning on Include my private events on a cloud container',
      (tester) async {
        final phone = _DialogFakePhoneCalendar(requireCloud: true);
        final phoneSync = buildPhoneSync(
          phone: phone,
          remoteEvents: [],
          deletedIds: [],
        );
        addTearDown(phoneSync.dispose);
        await phoneSync.setEnabled(true, allowCloud: true);
        expect(phoneSync.isCloudContainer, isTrue);
        expect(phoneSync.includePrivateEvents, isFalse);

        await pumpWithPhoneSync(tester, phoneSync);

        final privateSwitch = find.byKey(
          const ValueKey('phone_calendar_include_private'),
        );
        await tester.ensureVisible(privateSwitch);
        await tester.tap(privateSwitch);
        await tester.pumpAndSettle();

        expect(find.textContaining('syncs through iCloud'), findsWidgets);
        expect(find.text('Include private events'), findsOneWidget);
        expect(find.text('Keep off'), findsOneWidget);

        // Keep off leaves private events disabled.
        await tester.tap(
          find.byKey(const ValueKey('phone_calendar_cloud_private_cancel')),
        );
        await tester.pumpAndSettle();
        expect(phoneSync.includePrivateEvents, isFalse);

        // Confirming turns private events on.
        await tester.tap(privateSwitch);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('phone_calendar_cloud_private_confirm')),
        );
        await tester.pumpAndSettle();
        expect(phoneSync.includePrivateEvents, isTrue);
      },
    );

    testWidgets(
      'shows bulk-removal warning banner with Restore to phone and Delete from Quark actions',
      (tester) async {
        final phone = _DialogFakePhoneCalendar();
        final deletedIds = <int>[];
        final remoteEvents = [
          for (var i = 1; i <= 7; i++)
            CalendarEvent(
              id: i,
              title: 'Event $i',
              start: DateTime.utc(2027, 1, i, 10),
              end: DateTime.utc(2027, 1, i, 11),
              forMe: true,
              syncVersion: i,
            ),
        ];
        final phoneSync = buildPhoneSync(
          phone: phone,
          remoteEvents: remoteEvents,
          deletedIds: deletedIds,
        );
        addTearDown(phoneSync.dispose);
        await phoneSync.setEnabled(true);

        // Remove 6 of 7 events on the phone (> 5 and >= 50%) and sync to trip
        // the bulk-wipe circuit breaker.
        final calId = phone.calendars.keys.single;
        phone.eventsByCal[calId]!.removeRange(0, 6);
        await phoneSync.syncNow();
        expect(phoneSync.pendingBulkRemovalCount, 6);

        await pumpWithPhoneSync(tester, phoneSync);

        expect(
          find.text("6 events were removed from this phone's calendar"),
          findsOneWidget,
        );
        expect(find.text('Restore to phone'), findsOneWidget);
        expect(find.text('Delete from Quark'), findsOneWidget);

        final restoreButton = find.byKey(
          const ValueKey('phone_calendar_bulk_restore'),
        );
        await tester.ensureVisible(restoreButton);
        await tester.tap(restoreButton);
        await tester.pumpAndSettle();

        expect(phoneSync.pendingBulkRemovalCount, 0);
        expect(phone.eventsByCal[calId], hasLength(7));
        expect(deletedIds, isEmpty);

        // Trip again and confirm Delete from Quark.
        phone.eventsByCal[calId]!.removeRange(0, 6);
        await phoneSync.syncNow();
        await tester.pumpAndSettle();

        final deleteButton = find.byKey(
          const ValueKey('phone_calendar_bulk_delete'),
        );
        await tester.ensureVisible(deleteButton);
        await tester.tap(deleteButton);
        await tester.pumpAndSettle();

        expect(phoneSync.pendingBulkRemovalCount, 0);
        expect(deletedIds, hasLength(6));
      },
    );
  });
}

class _DialogFakePhoneCalendar implements PhoneCalendar {
  _DialogFakePhoneCalendar({
    this.isSupported = true,
    this.requireCloud = false,
  });

  @override
  final bool isSupported;

  final bool requireCloud;
  final Map<String, PhoneCalendarRef> calendars = {};
  final Map<String, List<PhoneCalendarEvent>> eventsByCal = {};
  int _seq = 1;

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Future<PhoneCalendarAccess> access() async => PhoneCalendarAccess.allowed;

  @override
  Future<PhoneCalendarAccess> requestAccess() async =>
      PhoneCalendarAccess.allowed;

  @override
  Future<PhoneCalendarRef?> calendar(String id) async => calendars[id];

  @override
  Future<PhoneCalendarRef> createCalendar({
    required String title,
    bool allowCloud = false,
  }) async {
    if (requireCloud && !allowCloud) {
      throw const PhoneCalendarNeedsCloud();
    }
    final id = 'cal-${_seq++}';
    final ref = PhoneCalendarRef(
      id: id,
      store: requireCloud
          ? PhoneCalendarStore.cloud
          : PhoneCalendarStore.device,
    );
    calendars[id] = ref;
    eventsByCal[id] = [];
    return ref;
  }

  @override
  Future<void> deleteCalendar(String id) async {
    calendars.remove(id);
    eventsByCal.remove(id);
  }

  @override
  Future<List<PhoneCalendarEvent>> events(
    String calendarId, {
    required DateTime from,
    required DateTime to,
  }) async =>
      List<PhoneCalendarEvent>.from(eventsByCal[calendarId] ?? const []);

  @override
  Future<String> saveEvent(String calendarId, PhoneCalendarEvent event) async {
    final list = eventsByCal.putIfAbsent(calendarId, () => []);
    final id = event.id ?? 'ev-${_seq++}';
    final stored = PhoneCalendarEvent(
      id: id,
      syncId: event.syncId,
      title: event.title,
      location: event.location,
      notes: event.notes,
      start: event.start,
      end: event.end,
      allDay: event.allDay,
      timeZone: event.timeZone,
      repeat: event.repeat,
      excludedStarts: event.excludedStarts,
      reminderMinutes: event.reminderMinutes,
    );
    final idx = list.indexWhere((e) => e.id == id);
    if (idx >= 0) {
      list[idx] = stored;
    } else {
      list.add(stored);
    }
    return id;
  }

  @override
  Future<void> deleteEvent(String calendarId, PhoneCalendarEvent event) async {
    eventsByCal[calendarId]?.removeWhere((e) => e.id == event.id);
  }

  @override
  Future<void> acknowledge(String calendarId, List<String> ids) async {}
}
