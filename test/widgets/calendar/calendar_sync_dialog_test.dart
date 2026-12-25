import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/followed_calendars_controller.dart';
import 'package:quark/models/calendar_link.dart';
import 'package:quark/models/followed_calendar.dart';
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
  const url = 'https://quark.local/api/v0/calendar/ical?calendarKey=a.b';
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
}
