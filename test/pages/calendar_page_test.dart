import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/pages/calendar_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/calendar_deleted_events_dialog.dart';
import 'package:quark/widgets/calendar/calendar_print_dialog_host.dart';
import 'package:quark/widgets/calendar/calendar_sync_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show narrowViewport, setViewport;
import '../support/text_scale.dart' show expectHoldsTogether, useLargeText;

/// The Calendar page (#1148, #2519): its views at their own URLs, Week by
/// default or the view chosen in Settings (#2521), the date kept across
/// switches, the event form, and weeks that start where the device's locale
/// says (#2539).
void main() {
  final settings = AppSettings.instance;
  final requests = <http.Request>[];

  /// The one time the fixtures and the page read (#5186), so a run that
  /// crosses midnight still agrees on what today is.
  final noon = DateTime(2026, 12, 16, 12);
  var now = noon;
  final today = CalendarDates.dateOnly(noon);
  final todayKey = CalendarDates.key(today);

  /// What the Quark answers a save over an existing event with.
  var updateStatus = 200;

  /// How the plumber's visit, event 1, repeats.
  var plumberRepeat = 'none';

  /// The plumber's visit as the last save left it, or null for as it began.
  Map<String, Object?>? plumberSaved;

  /// Whether the plumber's visit was deleted in a test.
  var plumberDeleted = false;

  /// Whether the household follows School terms, whose sports day is event
  /// 5 (#4885).
  var followsSchool = false;

  /// Whether event 1 (Plumber visit) is private (#4840).
  var plumberPrivate = false;

  /// Whether an unowned legacy event (id 6) is included (#4840).
  var includeUnowned = false;

  /// The account's own settings, as `GET /settings/me` answers (#4850).
  Map<String, Object?> mySettings = const {};

  /// The household's usernames, as `GET /calendar/people` lists them (#4835).
  var household = ['me', 'sam'];

  /// Soft-deleted events answered by `GET /calendar/events/deleted` (#4828).
  var deletedEvents = <Map<String, Object?>>[];

  /// Custom handler for `GET /calendar/events/search` (#4825).
  Future<http.Response> Function(String query)? searchResponder;

  /// Today at [hour], in UTC as the Quark sends it.
  String todayAt(int hour) => DateTime(
    today.year,
    today.month,
    today.day,
    hour,
  ).toUtc().toIso8601String();

  Map<String, Object?> event(
    int id,
    String title,
    int hour, {
    String owner = 'me',
    bool mine = true,
    String repeat = 'none',
    bool isPrivate = false,
  }) => {
    'owner': owner,
    'mine': mine,
    'private': isPrivate,
    'id': id,
    'calendarId': 1,
    'title': title,
    'notes': '',
    'location': '',
    'start': todayAt(hour),
    'end': todayAt(hour + 1),
    'allDay': false,
    'timeZone': '',
    'repeat': repeat,
    'reminderMinutes': null,
    'colorIndex': 0,
  };

  Map<String, Object?> plumber() =>
      plumberSaved ??
      event(
        1,
        'Plumber visit',
        9,
        repeat: plumberRepeat,
        isPrivate: plumberPrivate,
      );

  Future<void> clearHosts() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  }

  // AppSettings keeps the session token in the keystore.
  setUpAll(mockSecureStorage);

  setUp(() async {
    // A save asks the platform for its zone (#3732). Unanswered, that call
    // never completes inside a widget test, and the save never sends.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('org.autobutler.quark/time_zone'),
          (_) async => 'America/Los_Angeles',
        );
    requests.clear();
    now = noon;
    updateStatus = 200;
    plumberRepeat = 'none';
    plumberSaved = null;
    plumberDeleted = false;
    followsSchool = false;
    plumberPrivate = false;
    includeUnowned = false;
    mySettings = const {};
    household = ['me', 'sam'];
    deletedEvents = <Map<String, Object?>>[];
    searchResponder = null;
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request);
      if (request.url.path == '$apiBasePath/admin/users') {
        return http.Response(
          jsonEncode([
            {'id': 1, 'username': 'me', 'status': 'active'},
            {'id': 2, 'username': 'sam', 'status': 'active'},
            {'id': 3, 'username': 'newbie', 'status': 'pending'},
          ]),
          200,
        );
      }
      if (request.url.path == '$apiBasePath/calendar/events/1/move') {
        if (updateStatus != 200) {
          return http.Response('{"error":"no"}', updateStatus);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final series = {
          ...plumber(),
          'start': body['start'],
          'end': body['end'],
        };
        plumberSaved = series;
        final created = body['scope'] == 'all'
            ? null
            : event(9, 'Plumber visit', 9);
        return http.Response(
          jsonEncode({'series': series, 'created': ?created}),
          200,
        );
      }
      if (request.url.path == '$apiBasePath/calendar/events/1/occurrence') {
        if (updateStatus != 200) {
          return http.Response('{"error":"no"}', updateStatus);
        }
        if (request.method == 'DELETE') {
          final scope = request.url.queryParameters['scope'];
          if (scope == 'all') {
            plumberDeleted = true;
            return http.Response('{}', 200);
          }
          return http.Response(jsonEncode({'series': plumber()}), 200);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final series = {...plumber(), ...body};
        if (request.url.queryParameters['scope'] == 'all') {
          plumberSaved = series;
        }
        return http.Response(jsonEncode({'series': series}), 200);
      }
      if (request.method == 'GET' &&
          request.url.path == '$apiBasePath/calendar/events/deleted') {
        return http.Response(jsonEncode({'events': deletedEvents}), 200);
      }
      if (request.method == 'POST' &&
          request.url.path.endsWith('/restore') &&
          request.url.path.startsWith('$apiBasePath/calendar/events/')) {
        final id = int.parse(request.url.pathSegments[4]);
        if (id == 1) plumberDeleted = false;
        deletedEvents.removeWhere((e) => e['id'] == id);
        return http.Response(jsonEncode(plumber()), 200);
      }
      if (request.method == 'DELETE' &&
          request.url.path.startsWith('$apiBasePath/calendar/events/')) {
        final id = int.parse(request.url.pathSegments[4]);
        if (id == 1) {
          plumberDeleted = true;
          deletedEvents = [
            {
              ...plumber(),
              'deletedAt': now.toUtc().toIso8601String(),
              'deletedBy': 'me',
            },
            ...deletedEvents,
          ];
        }
        return http.Response('', 204);
      }
      if (request.url.path == '$apiBasePath/calendar/events/1') {
        if (request.method == 'PUT' && updateStatus == 200) {
          plumberSaved = {
            ...plumber(),
            ...jsonDecode(request.body) as Map<String, dynamic>,
          };
        }
        return http.Response(jsonEncode(plumber()), updateStatus);
      }
      if (request.url.path == '$apiBasePath/settings/me') {
        return http.Response(jsonEncode(mySettings), 200);
      }
      if (request.url.path == '$apiBasePath/calendar/people') {
        return http.Response(
          jsonEncode({
            'people': [
              for (final (i, name) in household.indexed)
                {'id': i + 1, 'username': name, 'colorIndex': i},
            ],
          }),
          200,
        );
      }
      if (request.url.path == '$apiBasePath/calendar/followed') {
        return http.Response(
          jsonEncode({
            'calendars': [
              if (followsSchool)
                {'id': 3, 'name': 'School terms', 'colorIndex': 2},
            ],
          }),
          200,
        );
      }
      if (request.url.path == '$apiBasePath/calendar/events/search') {
        final q = request.url.queryParameters['q'] ?? '';
        if (searchResponder != null) {
          return searchResponder!(q);
        }
        return http.Response(jsonEncode({'results': const []}), 200);
      }
      if (request.url.path == '$apiBasePath/calendar/events') {
        if (request.method == 'POST') {
          return http.Response(jsonEncode(event(9, 'Dentist', 10)), 201);
        }
        return http.Response(
          jsonEncode({
            'events': [
              if (!plumberDeleted) plumber(),
              event(2, 'Soccer practice', 13, owner: 'sam', mine: false),
              if (followsSchool)
                {
                  ...event(5, 'Sports day', 15, owner: '', mine: false),
                  'calendarId': 3,
                  'readOnly': true,
                },
              if (includeUnowned)
                event(6, 'Legacy event', 16, owner: '', mine: false),
            ],
          }),
          200,
        );
      }
      return http.Response('', 404);
    });
    await clearHosts();
    await settings.addHost(
      HostEntry(name: 'Home', hostAddress: 'https://quark.local'),
    );
    // Signed in as "me", who lists the household (#4835).
    await settings.setSessionToken('session');
    await settings.setUsername('me');
  });

  tearDown(() async {
    await settings.setSessionToken(null);
    await settings.setUsername(null);
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    settings.defaultCalendarView.value = null;
    await clearHosts();
  });

  Future<GoRouter> pumpCalendar(
    WidgetTester tester,
    String location,
    Size size, {
    GoRouterRedirect? redirect,
  }) async {
    setViewport(tester, size);

    final r = GoRouter(
      initialLocation: location,
      redirect: redirect,
      routes: tabbedRoutes(
        path: AppRoutes.calendar,
        tabs: CalendarView.values,
        keepQuery: true,
        initialTab: (context) => CalendarView.opening(
          settings.defaultCalendarView.value,
          phone: QuarkAppBar.isCompact(context),
        ),
        builder: (view, onViewSelected) => CalendarPage(
          view: view,
          onViewSelected: onViewSelected,
          clock: () => now,
        ),
      ),
    );
    addTearDown(r.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: r,
      ),
    );
    await tester.pumpAndSettle();
    return r;
  }

  String at(GoRouter r) => r.routerDelegate.currentConfiguration.uri.toString();

  List<http.Request> listCalls() => [
    for (final r in requests)
      if (r.method == 'GET' && r.url.path == '$apiBasePath/calendar/events') r,
  ];

  for (final (name, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    // #4231: a phone opens on List, anything wider on Week.
    testWidgets('$name: /calendar opens on this week', (tester) async {
      final r = await pumpCalendar(tester, AppRoutes.calendar, size);
      final phone = name == 'narrow';

      expect(at(r), phone ? '/calendar/list' : '/calendar/week');
      expect(find.text('Calendar'), findsOneWidget);
      expect(
        find.byKey(
          ValueKey(
            phone
                ? 'calendar_agenda_day_$todayKey'
                : 'calendar_day_header_$todayKey',
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('Plumber visit'), findsOneWidget);
      expect(listCalls(), isNotEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$name: /calendar opens on the view chosen in Settings', (
      tester,
    ) async {
      settings.defaultCalendarView.value = CalendarView.month;
      final r = await pumpCalendar(tester, AppRoutes.calendar, size);

      expect(at(r), '/calendar/month');
      expect(tester.takeException(), isNull);

      // A link naming a view still wins.
      r.go(AppRoutes.calendarView(CalendarView.day));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/day');
      expect(tester.takeException(), isNull);
    });

    testWidgets('$name: each view renders without overflow', (tester) async {
      for (final view in CalendarView.values) {
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(view, date: today),
          size,
        );
        expect(tester.takeException(), isNull, reason: view.slug);
        // Upcoming leaves out timed events already over, and a 9 AM one is
        // over for most of the day.
        // A phone's month marks events with dots rather than clipped
        // titles (#2541), and lists the selected date's under it (#4862).
        if (view == CalendarView.month && name == 'narrow') {
          expect(
            find.byKey(ValueKey('calendar_dots_$todayKey')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('calendar_month_day_heading')),
            findsOneWidget,
          );
          expect(find.text('Plumber visit'), findsOneWidget);
        } else if (view != CalendarView.upcoming) {
          expect(find.text('Plumber visit'), findsOneWidget, reason: view.slug);
        }
      }
    });

    testWidgets('$name: the arrows step and the URL follows', (tester) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.day, date: DateTime(2026, 9, 29)),
        size,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_next')));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/day?date=2026-09-30');
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byKey(const ValueKey('calendar_prev')));
        await tester.pumpAndSettle();
      }
      expect(at(r), '/calendar/day?date=2026-09-28');
    });

    testWidgets('$name: the title picks a date and the URL follows', (
      tester,
    ) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week, date: DateTime(2026, 9, 29)),
        size,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_jump_to_date')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/week?date=2026-09-29');

      await tester.tap(find.byKey(const ValueKey('calendar_jump_to_date')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('17'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/week?date=2026-09-17');
    });

    // #2888: the app's router asks the Quark whether the calendar is on before
    // every calendar URL, so a step waits a round trip for its route. The
    // arrows step the page at once and the URL catches up, so the heading and
    // the grid move together on the tap rather than after the probe.
    testWidgets('$name: the arrows step at once and the URL follows (#2888)', (
      tester,
    ) async {
      const probe = Duration(milliseconds: 500);
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week, date: DateTime(2026, 10, 7)),
        size,
        redirect: (_, _) async {
          await Future<void>.delayed(probe);
          return null;
        },
      );
      await tester.pump(probe);
      await tester.pumpAndSettle();

      String heading() => tester
          .widget<Text>(
            find.descendant(
              of: find.byType(CalendarPeriodHeader),
              matching: find.byType(Text),
            ),
          )
          .data!;
      String week(int from, int to) => CalendarLabels.range(
        DateTime(2026, 10, from),
        DateTime(2026, 10, to),
        short: size.width < QuarkAppBarBottom.collapseBreakpoint,
      );

      expect(heading(), week(4, 10));
      await tester.tap(find.byKey(const ValueKey('calendar_next')));
      await tester.pump();
      expect(heading(), week(11, 17));
      expect(
        find.byKey(const ValueKey('calendar_day_header_2026-10-11')),
        findsOneWidget,
      );

      // A second step before the first route lands goes on from it.
      await tester.tap(find.byKey(const ValueKey('calendar_next')));
      await tester.pump();
      expect(heading(), week(18, 24));
      await tester.pump(probe * 2);
      await tester.pumpAndSettle();
      expect(heading(), week(18, 24));
      expect(at(r), '/calendar/week?date=2026-10-21');
    });

    testWidgets('$name: New event opens the form and saves it', (tester) async {
      mySettings = {
        'newEventReminders': {'timed': 15, 'allDay': null},
      };
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.month, date: DateTime(2027, 3, 12)),
        size,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_new_event')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(CalendarEventEditor),
          matching: find.text('New event'),
        ),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('event_title')),
        'Dentist',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('event_save')));
      await tester.pumpAndSettle();

      final post = requests.singleWhere((q) => q.method == 'POST');
      expect(jsonDecode(post.body)['title'], 'Dentist');
      // #4850: a new event starts with the account's reminder.
      expect(jsonDecode(post.body)['reminderMinutes'], 15);
      expect(find.byType(CalendarEventEditor), findsNothing);
      // #320: saving leaves the month on screen where it was.
      expect(at(r), '/calendar/month?date=2027-03-12');
    });

    testWidgets('$name: Save stays off until there is a title', (tester) async {
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week),
        size,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_new_event')));
      await tester.pumpAndSettle();
      final save = find.byKey(const ValueKey('event_save'));
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.byType(CalendarEventEditor), findsOneWidget);
      expect(requests.where((q) => q.method == 'POST'), isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('event_title')),
        'Dentist',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    });

    testWidgets(
      '$name: tapping an event opens details first, then Edit, Copy, and Delete '
      '(#4823)',
      (tester) async {
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day, date: today),
          size,
        );
        await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
        await tester.pumpAndSettle();
        expect(find.byType(CalendarEventDetails), findsOneWidget);
        expect(find.byType(CalendarEventEditor), findsNothing);
        expect(find.text('Added by me'), findsOneWidget);

        // Edit opens today's form for the existing event.
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();
        expect(find.text('Edit event'), findsOneWidget);
        expect(find.byKey(const ValueKey('event_delete')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('event_cancel')));
        await tester.pumpAndSettle();

        // Copy opens the form as a new event with the same fields on the same date.
        await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_copy')));
        await tester.pumpAndSettle();
        final editor = tester.widget<CalendarEventEditor>(
          find.byType(CalendarEventEditor),
        );
        expect(editor.isNew, isTrue);
        expect(editor.draft.title, 'Plumber visit');
        expect(editor.draft.start.year, today.year);
        expect(editor.draft.start.month, today.month);
        expect(editor.draft.start.day, today.day);
        await tester.tap(find.byKey(const ValueKey('event_cancel')));
        await tester.pumpAndSettle();

        // Delete confirms and deletes directly from the details view.
        await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_delete')));
        await tester.pumpAndSettle();
        expect(find.text('Delete Plumber visit?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('delete_event_confirm')));
        await tester.pumpAndSettle();
        expect(
          requests.where(
            (r) =>
                r.method == 'DELETE' &&
                r.url.path == '$apiBasePath/calendar/events/1',
          ),
          hasLength(1),
        );
        expect(find.byType(CalendarEventDetails), findsNothing);
      },
    );

    testWidgets(
      '$name: keyboard Enter on a focused event opens details and Escape closes '
      '(#4823)',
      (tester) async {
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day, date: today),
          size,
        );
        final focus = Focus.of(tester.element(find.text('Plumber visit')));
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.byType(CalendarEventDetails), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(CalendarEventDetails), findsNothing);
      },
    );
  }

  testWidgets('a followed event opens to read, and Copy opens a new event '
      '(#4885)', (tester) async {
    followsSchool = true;
    await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.day, date: today),
      const Size(1280, 800),
    );
    await tester.tap(find.byKey(ValueKey('calendar_event_5_$todayKey')));
    await tester.pumpAndSettle();
    expect(find.text('From School terms'), findsOneWidget);
    expect(find.byKey(const ValueKey('event_delete')), findsNothing);
    expect(find.text('Edit event'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('followed_event_copy')));
    await tester.pumpAndSettle();
    final editor = tester.widget<CalendarEventEditor>(
      find.byType(CalendarEventEditor),
    );
    expect(editor.isNew, isTrue);
    expect(editor.draft.title, 'Sports day');
  });

  group('dragging an event (#2526)', () {
    final plumber = find.byKey(ValueKey('calendar_event_1_$todayKey'));
    // Toward the middle of the week, so the day beside today is on show
    // whatever day the test runs.
    final way = CalendarDates.isSameDay(today, CalendarDates.weekOf(today).last)
        ? -1
        : 1;

    /// Drags the plumber's visit one day [way] with a mouse.
    Future<void> dragADay(WidgetTester tester) async {
      final column = tester.getSize(
        find.byKey(ValueKey('calendar_slot_${todayKey}_9')),
      );
      final mouse = await tester.startGesture(
        tester.getTopLeft(plumber) + const Offset(20, 8),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 4; i++) {
        await mouse.moveBy(Offset(way * column.width / 4, 0));
        await tester.pump();
      }
      await mouse.up();
      await tester.pumpAndSettle();
    }

    testWidgets('sideways in Week saves it a day on, and the week stays', (
      tester,
    ) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week),
        const Size(1280, 800),
      );
      await dragADay(tester);

      final save = requests.singleWhere((r) => r.method == 'PUT');
      final body = jsonDecode(save.body) as Map<String, dynamic>;
      DateTime beside(int hour) =>
          DateTime(today.year, today.month, today.day + way, hour);
      expect(body['start'], beside(9).toUtc().toIso8601String());
      expect(body['end'], beside(10).toUtc().toIso8601String());
      expect(body['title'], 'Plumber visit');
      // The swipe that steps a week did not take the drag.
      expect(at(r), '/calendar/week');
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('a drag says where the event went, and Undo puts it back '
        '(#3184)', (tester) async {
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week),
        const Size(1280, 800),
      );
      await dragADay(tester);
      final beside = DateTime(today.year, today.month, today.day + way, 9);
      expect(
        find.text(
          'Moved to ${CalendarLabels.weekdayShort(beside.weekday)} '
          '9:00 AM',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('calendar_move_undo')));
      await tester.pumpAndSettle();
      final saves = requests.where((r) => r.method == 'PUT').toList();
      expect(saves, hasLength(2));
      final body = jsonDecode(saves.last.body) as Map<String, dynamic>;
      expect(body['start'], todayAt(9));
      expect(body['end'], todayAt(10));
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('a repeating event asks which occurrences move (#3215)', (
      tester,
    ) async {
      plumberRepeat = 'weekly';

      // Each choice starts from the visit where it began. "This event" skips
      // the dragged day, so a later drag cannot look for that same chip.
      Future<void> dragAndTap(String key) async {
        requests.clear();
        plumberSaved = null;
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.week),
          const Size(1280, 800),
        );
        await dragADay(tester);
        expect(
          find.byKey(const ValueKey('calendar_move_this')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('calendar_move_following')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('calendar_move_all')), findsOneWidget);
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }

      await dragAndTap('calendar_move_cancel');
      expect(requests.where((r) => r.url.path.endsWith('/move')), isEmpty);
      expect(plumber, findsOneWidget);

      for (final (key, scope) in [
        ('calendar_move_this', 'one'),
        ('calendar_move_following', 'following'),
        ('calendar_move_all', 'all'),
      ]) {
        await dragAndTap(key);
        final body =
            jsonDecode(
                  requests.lastWhere((r) => r.url.path.endsWith('/move')).body,
                )
                as Map<String, dynamic>;
        expect(body['scope'], scope, reason: key);
        expect(requests.where((r) => r.method == 'PUT'), isEmpty);
      }
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Ctrl+Z puts a repeating move back (#3215)', (tester) async {
      plumberRepeat = 'weekly';
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week),
        const Size(1280, 800),
      );
      await dragADay(tester);
      await tester.tap(find.byKey(const ValueKey('calendar_move_all')));
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      final restore = requests.lastWhere((r) => r.method == 'PUT');
      final body = jsonDecode(restore.body) as Map<String, dynamic>;
      expect(body['start'], todayAt(9));
      expect(body['end'], todayAt(10));
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('narrow: the move question fits and Cancel leaves it', (
      tester,
    ) async {
      plumberRepeat = 'weekly';
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.day, date: today),
        const Size(360, 640),
      );
      final finger = await tester.startGesture(
        tester.getTopLeft(plumber) + const Offset(20, 8),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await finger.moveBy(const Offset(0, 32));
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('calendar_move_following')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_move_cancel')));
      await tester.pumpAndSettle();
      expect(requests.where((r) => r.url.path.endsWith('/move')), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a move the Quark refuses says so and goes back', (
      tester,
    ) async {
      updateStatus = 500;
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week),
        const Size(1280, 800),
      );
      await dragADay(tester);

      expect(
        find.text(
          Errors.message(const ApiException(500, ''), 'move the event'),
        ),
        findsOneWidget,
      );
      expect(plumber, findsOneWidget);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('narrow: a held event drags to a later time', (tester) async {
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.day, date: today),
        const Size(360, 640),
      );
      final finger = await tester.startGesture(
        tester.getTopLeft(plumber) + const Offset(20, 8),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await finger.moveBy(const Offset(0, 32));
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();

      final save = requests.singleWhere((r) => r.method == 'PUT');
      final body = jsonDecode(save.body) as Map<String, dynamic>;
      expect(
        body['start'],
        DateTime(
          today.year,
          today.month,
          today.day,
          9,
          30,
        ).toUtc().toIso8601String(),
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('wide: switching views keeps the date', (tester) async {
    final r = await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.day, date: DateTime(2026, 9, 29)),
      const Size(1280, 800),
    );
    await tester.tap(find.byKey(const ValueKey('bar_segment_month')));
    await tester.pumpAndSettle();
    expect(at(r), '/calendar/month?date=2026-09-29');
    expect(find.text('September 2026'), findsOneWidget);
  });

  testWidgets('just before midnight, today is still the day it was (#5186)', (
    tester,
  ) async {
    now = DateTime(today.year, today.month, today.day, 23, 59, 59);
    final r = await pumpCalendar(
      tester,
      AppRoutes.calendar,
      const Size(1280, 800),
    );
    expect(
      find.byKey(ValueKey('calendar_day_header_$todayKey')),
      findsOneWidget,
    );
    expect(find.text('Plumber visit'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('calendar_next')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar_today')));
    await tester.pumpAndSettle();
    expect(at(r), '/calendar/week?date=$todayKey');
  });

  testWidgets('narrow: the view menu switches views and goes to today', (
    tester,
  ) async {
    final r = await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.month, date: DateTime(2026, 9, 29)),
      const Size(360, 640),
    );
    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar_menu_week')));
    await tester.pumpAndSettle();
    expect(at(r), '/calendar/week?date=2026-09-29');

    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar_menu_today')));
    await tester.pumpAndSettle();
    expect(at(r), '/calendar/week?date=$todayKey');
  });

  for (final (name, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('$name: My events hides everyone else (#2544)', (tester) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.day, date: today),
        size,
      );
      expect(find.text('Soccer practice'), findsOneWidget);

      // A phone keeps the filter in the view menu (#4231).
      Future<void> filter(String key) async {
        if (name == 'narrow') {
          await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(ValueKey(key)));
      }

      await filter('calendar_filter_mine');
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/day?date=$todayKey&mine=true');
      expect(find.text('Plumber visit'), findsOneWidget);
      expect(find.text('Soccer practice'), findsNothing);

      // The filter stays through a step and a view switch.
      await tester.tap(find.byKey(const ValueKey('calendar_next')));
      await tester.pumpAndSettle();
      expect(at(r), contains('mine=true'));

      await filter('calendar_filter_everyone');
      await tester.pumpAndSettle();
      expect(at(r), isNot(contains('mine')));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a person in the URL narrows to their events', (tester) async {
    await pumpCalendar(
      tester,
      '${AppRoutes.calendarView(CalendarView.day, date: today)}&person=sam',
      const Size(1280, 800),
    );
    expect(find.text('Soccer practice'), findsOneWidget);
    expect(find.text('Plumber visit'), findsNothing);
  });

  // #4835: the person chip is every account's, not only an admin's.
  testWidgets('anyone picks one person from the household', (tester) async {
    final r = await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.day, date: today),
      const Size(1280, 800),
    );
    await tester.tap(find.byKey(const ValueKey('calendar_filter_people')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar_filter_person_sam')));
    await tester.pumpAndSettle();
    expect(at(r), '/calendar/day?date=$todayKey&person=sam');
    expect(find.text('Soccer practice'), findsOneWidget);
    expect(find.text('Plumber visit'), findsNothing);

    // The person stays through a view switch and a reload.
    await tester.tap(find.byKey(const ValueKey('bar_segment_list')));
    await tester.pumpAndSettle();
    expect(at(r), contains('person=sam'));
    final reloaded = await pumpCalendar(tester, at(r), const Size(1280, 800));
    expect(at(reloaded), contains('person=sam'));
    expect(find.text('Soccer practice'), findsOneWidget);
    expect(find.text('Plumber visit'), findsNothing);
  });

  testWidgets('one account has no filter and no Who row (#4835)', (
    tester,
  ) async {
    household = ['me'];
    await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.week),
      const Size(1280, 800),
    );
    expect(find.byType(CalendarPersonFilter), findsNothing);
    expect(find.byType(CalendarEventPeople), findsNothing);
    await tester.tap(find.byKey(const ValueKey('calendar_new_event')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('event_who_everyone')), findsNothing);
  });

  testWidgets('a list row shows whose the event is (#4835)', (tester) async {
    await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.list, date: today),
      const Size(1280, 800),
    );
    expect(find.byType(CalendarEventPeople), findsNWidgets(2));
    expect(find.byKey(const ValueKey('avatar_sam')), findsOneWidget);
    expect(find.byKey(const ValueKey('avatar_me')), findsOneWidget);
  });

  testWidgets('a new event is for its maker, and the Who row adds people '
      '(#4835)', (tester) async {
    await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.week),
      const Size(1280, 800),
    );
    await tester.tap(find.byKey(const ValueKey('calendar_new_event')));
    await tester.pumpAndSettle();
    final me = tester.widget<FilterChip>(
      find.byKey(const ValueKey('event_who_me')),
    );
    expect(me.selected, isTrue);

    await tester.enterText(
      find.byKey(const ValueKey('event_title')),
      'Dentist',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('event_who_sam')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event_save')));
    await tester.pumpAndSettle();

    final post = requests.lastWhere(
      (r) => r.method == 'POST' && r.url.path == '$apiBasePath/calendar/events',
    );
    final body = jsonDecode(post.body) as Map<String, dynamic>;
    expect(body['people'], ['me', 'sam']);
    expect(body['household'], isFalse);
  });

  testWidgets('a month date opens that day', (tester) async {
    final r = await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.month, date: DateTime(2026, 9, 29)),
      const Size(1280, 800),
    );
    await tester.tap(find.byKey(const ValueKey('calendar_day_2026-09-15')));
    await tester.pumpAndSettle();
    expect(at(r), '/calendar/day?date=2026-09-15');
  });

  testWidgets('an unknown view falls back to Week with the date kept', (
    tester,
  ) async {
    final r = await pumpCalendar(
      tester,
      '/calendar/year?date=2026-09-29',
      const Size(1280, 800),
    );
    expect(at(r), '/calendar/week?date=2026-09-29');
  });

  testWidgets('Print sits in the wide bar and offers the month on Month '
      '(#4867)', (tester) async {
    await pumpCalendar(
      tester,
      AppRoutes.calendarView(CalendarView.month, date: today),
      const Size(1280, 800),
    );
    expect(find.byTooltip('Print'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_print')));
    await tester.pumpAndSettle();
    expect(find.byType(CalendarPrintDialogHost), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar_print_layout_month')),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        "Everyone's calendar, ${CalendarLabels.monthTitle(today)}",
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('calendar_print_cancel')));
    await tester.pumpAndSettle();
    expect(find.byType(CalendarPrintDialogHost), findsNothing);
  });

  // #4231: a phone opens on a list by day under a week strip.
  group('on a phone', () {
    testWidgets('the default view is List, titles on one line', (tester) async {
      // One account, so no avatars take the title's room.
      household = ['me'];
      final r = await pumpCalendar(tester, AppRoutes.calendar, narrowViewport);
      expect(at(r), '/calendar/list');
      expect(find.byKey(ValueKey('calendar_strip_$todayKey')), findsOneWidget);

      for (final title in ['Plumber visit', 'Soccer practice']) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(title),
        );
        expect(paragraph.maxLines, 1, reason: title);
        // The test font draws every glyph a square em, so the measured
        // times column leaves "Soccer practice" its ellipsis on a phone.
        if (title == 'Plumber visit') {
          expect(paragraph.didExceedMaxLines, isFalse, reason: title);
        }
      }
      expect(tester.takeException(), isNull);
    });

    // #4869: a phone at twice the text size, in each view it opens to and
    // with the event form over it.
    for (final view in [
      CalendarView.list,
      CalendarView.month,
      CalendarView.upcoming,
    ]) {
      testWidgets('${view.slug} holds together at 200% text, and so does the '
          'form', (tester) async {
        useLargeText(tester, narrowViewport);
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(view),
          narrowViewport,
        );
        await expectHoldsTogether(tester, narrowViewport);

        await tester.tap(find.byKey(const ValueKey('calendar_new_event')));
        await tester.pumpAndSettle();
        expect(find.byType(CalendarEventEditor), findsOneWidget);
        await expectHoldsTogether(tester, narrowViewport);
      });
    }

    testWidgets('New event is the + button, Sync is under More', (
      tester,
    ) async {
      await pumpCalendar(tester, AppRoutes.calendar, narrowViewport);
      expect(find.byType(QuarkCreateFab), findsOneWidget);
      expect(find.byType(CalendarPersonFilter), findsNothing);

      await tester.tap(find.byKey(const ValueKey('calendar_new_event')));
      await tester.pumpAndSettle();
      expect(find.byType(CalendarEventEditor), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('event_cancel')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('calendar_sync')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('calendar_more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar_sync')));
      await tester.pumpAndSettle();
      expect(find.byType(CalendarSyncDialog), findsOneWidget);
    });

    testWidgets('Print is under More and prints the list (#4867)', (
      tester,
    ) async {
      await pumpCalendar(tester, AppRoutes.calendar, narrowViewport);
      expect(find.byKey(const ValueKey('calendar_print')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('calendar_more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar_print')));
      await tester.pumpAndSettle();
      expect(find.byType(CalendarPrintDialogHost), findsOneWidget);
      // List shows a week, so the month grid is not on offer.
      expect(
        find.byKey(const ValueKey('calendar_print_layout_month')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the view menu offers List, Week and Month', (tester) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.month, date: DateTime(2026, 9, 29)),
        narrowViewport,
      );
      await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
      await tester.pumpAndSettle();
      for (final view in CalendarView.values) {
        expect(
          find.byKey(ValueKey('calendar_menu_${view.slug}')),
          [
                CalendarView.list,
                CalendarView.week,
                CalendarView.month,
              ].contains(view)
              ? findsOneWidget
              : findsNothing,
          reason: view.slug,
        );
      }
      await tester.tap(find.byKey(const ValueKey('calendar_menu_list')));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/list?date=2026-09-29');
      // Every event is today, so that week is empty and says so.
      expect(
        find.byKey(const ValueKey('calendar_agenda_empty_week')),
        findsOneWidget,
      );
    });

    // #4860: an empty week links to the next event, and the link goes there.
    testWidgets('an empty List week goes to the next event', (tester) async {
      final earlier = CalendarDates.addDays(today, -14);
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.list, date: earlier),
        narrowViewport,
      );
      await tester.pumpAndSettle();
      expect(find.text('Nothing this week'), findsOneWidget);
      expect(find.textContaining('Next: Plumber visit'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('calendar_agenda_next')));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/list?date=$todayKey');
      expect(
        find.byKey(ValueKey('calendar_agenda_day_$todayKey')),
        findsOneWidget,
      );
    });

    // #4862: Month lists the selected date under the grid, and the date is
    // the address bar's.
    testWidgets('Month lists the selected date under the grid', (tester) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.month),
        narrowViewport,
      );
      // Today is selected on opening, its events on screen under the grid.
      for (final title in ['Plumber visit', 'Soccer practice']) {
        final row = find.text(title);
        expect(row, findsOneWidget, reason: title);
        expect(
          tester.getRect(row).bottom,
          lessThanOrEqualTo(narrowViewport.height),
          reason: title,
        );
      }

      // Another date changes the list and keeps the month.
      final other = CalendarDates.addDays(today, today.day < 15 ? 1 : -1);
      final otherKey = CalendarDates.key(other);
      await tester.tap(find.byKey(ValueKey('calendar_day_$otherKey')));
      await tester.pumpAndSettle();
      expect(at(r), startsWith('/calendar/month?date=$otherKey'));
      expect(find.text('Nothing on this day'), findsOneWidget);
      expect(find.text('Plumber visit'), findsNothing);

      // The selected date again opens it in Day.
      await tester.tap(find.byKey(ValueKey('calendar_day_$otherKey')));
      await tester.pumpAndSettle();
      expect(at(r), startsWith('/calendar/day?date=$otherKey'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the month list heading opens the day', (tester) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.month, date: DateTime(2026, 9, 15)),
        narrowViewport,
      );
      await tester.tap(
        find.byKey(const ValueKey('calendar_month_day_heading')),
      );
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/day?date=2026-09-15');
    });

    testWidgets('Month steps keep the day of the month', (tester) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.month, date: DateTime(2027, 1, 31)),
        narrowViewport,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_next')));
      await tester.pumpAndSettle();
      // February has no 31st, so its last date.
      expect(at(r), '/calendar/month?date=2027-02-28');
      await tester.tap(find.byKey(const ValueKey('calendar_prev')));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/month?date=2027-01-28');
      expect(
        find.byKey(const ValueKey('calendar_month_day_heading')),
        findsOneWidget,
      );
    });

    testWidgets('List steps a week at a time', (tester) async {
      final r = await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.list, date: DateTime(2026, 9, 29)),
        narrowViewport,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_next')));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/list?date=2026-10-06');
      expect(
        find.byKey(const ValueKey('calendar_strip_2026-10-06')),
        findsOneWidget,
      );
    });
  });

  group('week start follows the device locale (#2539)', () {
    void deviceLocale(WidgetTester tester, Locale locale) {
      tester.platformDispatcher.localeTestValue = locale;
      tester.platformDispatcher.localesTestValue = [locale];
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    }

    /// The local date the last events load started from.
    DateTime loadedFrom() =>
        DateTime.parse(listCalls().last.url.queryParameters['from']!).toLocal();

    for (final (name, size) in [
      ('narrow', const Size(360, 640)),
      ('wide', const Size(1280, 800)),
    ]) {
      testWidgets('$name: a Monday-first device starts the week on Monday', (
        tester,
      ) async {
        deviceLocale(tester, const Locale('de', 'DE'));
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(
            CalendarView.week,
            date: DateTime(2026, 9, 29),
          ),
          size,
        );
        expect(
          find.byKey(const ValueKey('calendar_day_header_2026-09-28')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('calendar_day_header_2026-09-27')),
          findsNothing,
        );
        expect(loadedFrom(), DateTime(2026, 9, 28));
      });

      testWidgets('$name: a Monday-first device starts month rows on Monday', (
        tester,
      ) async {
        deviceLocale(tester, const Locale('en', 'GB'));
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(
            CalendarView.month,
            date: DateTime(2026, 9, 29),
          ),
          size,
        );
        expect(
          find.byKey(const ValueKey('calendar_day_2026-08-31')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('calendar_day_2026-08-30')),
          findsNothing,
        );
        expect(loadedFrom(), DateTime(2026, 8, 31));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a Saturday-first device starts the week on Saturday', (
      tester,
    ) async {
      deviceLocale(tester, const Locale('fa', 'IR'));
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week, date: DateTime(2026, 9, 29)),
        const Size(1280, 800),
      );
      expect(
        find.byKey(const ValueKey('calendar_day_header_2026-09-26')),
        findsOneWidget,
      );
      expect(loadedFrom(), DateTime(2026, 9, 26));
    });

    testWidgets('a US device keeps Sunday', (tester) async {
      deviceLocale(tester, const Locale('en', 'US'));
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.month, date: DateTime(2026, 9, 29)),
        const Size(1280, 800),
      );
      expect(
        find.byKey(const ValueKey('calendar_day_2026-08-30')),
        findsOneWidget,
      );
      expect(loadedFrom(), DateTime(2026, 8, 30));
    });
  });

  group('scoped edit and delete in the event form (#4818)', () {
    testWidgets(
      'opening a later occurrence shows that occurrence date and times while '
      'the repeat row describes the series',
      (tester) async {
        plumberRepeat = 'weekly';
        final nextWeek = CalendarDates.addDays(today, 7);
        final nextWeekKey = CalendarDates.key(nextWeek);
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day, date: nextWeek),
          const Size(1280, 800),
        );

        await tester.tap(find.byKey(ValueKey('calendar_event_1_$nextWeekKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();

        expect(find.text('Edit event'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('event_start_date')),
            matching: find.text(CalendarLabels.date(nextWeek)),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('event_end_date')),
            matching: find.text(CalendarLabels.date(nextWeek)),
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            '${CalendarLabels.repeat(CalendarRepeat.weekly, nextWeek)}.',
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('Changes apply to every repeat'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'editing a repeating event asks scope and calls PUT /occurrence',
      (tester) async {
        plumberRepeat = 'weekly';
        final nextWeek = CalendarDates.addDays(today, 7);
        final nextWeekKey = CalendarDates.key(nextWeek);
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day, date: nextWeek),
          const Size(1280, 800),
        );

        await tester.tap(find.byKey(ValueKey('calendar_event_1_$nextWeekKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('event_title')),
          'Annual plumber check',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('event_save')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('calendar_edit_this')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const ValueKey('calendar_edit_following')),
              )
              .autofocus,
          isTrue,
        );

        await tester.tap(find.byKey(const ValueKey('calendar_edit_following')));
        await tester.pumpAndSettle();

        final put = requests.lastWhere(
          (r) =>
              r.method == 'PUT' &&
              r.url.path == '$apiBasePath/calendar/events/1/occurrence',
        );
        expect(put.url.queryParameters['scope'], 'following');
        expect(
          put.url.queryParameters['occurrenceStart'],
          DateTime(
            nextWeek.year,
            nextWeek.month,
            nextWeek.day,
            9,
          ).toUtc().toIso8601String(),
        );
        expect(jsonDecode(put.body)['title'], 'Annual plumber check');
        expect(find.byType(CalendarEventEditor), findsNothing);
      },
    );

    testWidgets('changing the repeat rule offers only following and all', (
      tester,
    ) async {
      plumberRepeat = 'weekly';
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.day, date: today),
        const Size(1280, 800),
      );

      await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('event_details_edit')));
      await tester.pumpAndSettle();

      final daily = find.byKey(const ValueKey('event_repeat_daily'));
      await tester.ensureVisible(daily);
      await tester.tap(daily);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('event_save')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('calendar_edit_this')), findsNothing);
      expect(
        find.byKey(const ValueKey('calendar_edit_following')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('calendar_edit_all')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('calendar_edit_cancel')));
      await tester.pumpAndSettle();
      expect(
        requests.where(
          (r) => r.url.path == '$apiBasePath/calendar/events/1/occurrence',
        ),
        isEmpty,
      );
    });

    testWidgets(
      'deleting a repeating event asks scope and calls DELETE /occurrence',
      (tester) async {
        plumberRepeat = 'weekly';
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day, date: today),
          const Size(1280, 800),
        );

        await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_delete')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('calendar_delete_this')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('calendar_delete_following')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('calendar_delete_all')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('calendar_delete_all')));
        await tester.pumpAndSettle();

        final del = requests.lastWhere(
          (r) =>
              r.method == 'DELETE' &&
              r.url.path == '$apiBasePath/calendar/events/1/occurrence',
        );
        expect(del.url.queryParameters['scope'], 'all');
        expect(find.byType(CalendarEventEditor), findsNothing);
      },
    );

    testWidgets(
      'a failed scoped save shows Errors.message and keeps the form open',
      (tester) async {
        plumberRepeat = 'weekly';
        updateStatus = 500;
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day, date: today),
          const Size(1280, 800),
        );

        await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('event_title')),
          'Broken update',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('event_save')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('calendar_edit_this')));
        await tester.pumpAndSettle();

        expect(find.byType(CalendarEventEditor), findsOneWidget);
        expect(
          find.text(
            Errors.message(const ApiException(500, ''), 'save the event'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  // #4820: creating and editing a birthday from the Calendar page.
  group('birthdays and anniversaries (#4820)', () {
    for (final (name, size) in [
      ('phone', const Size(390, 844)),
      ('desktop', const Size(1280, 800)),
    ]) {
      testWidgets('$name: New event creates a birthday with the short form', (
        tester,
      ) async {
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(
            CalendarView.month,
            date: DateTime(2027, 5, 10),
          ),
          size,
        );
        await tester.tap(find.byKey(const ValueKey('calendar_new_event')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('event_kind_birthday')));
        await tester.pumpAndSettle();
        expect(find.text('New birthday'), findsOneWidget);
        expect(find.byKey(const ValueKey('event_location')), findsNothing);
        expect(find.byKey(const ValueKey('event_repeat_none')), findsNothing);

        await tester.enterText(
          find.byKey(const ValueKey('event_occasion_name')),
          'Ada',
        );
        await tester.enterText(
          find.byKey(const ValueKey('event_occasion_year')),
          '2018',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('event_save')));
        await tester.pumpAndSettle();

        final post = requests.singleWhere((q) => q.method == 'POST');
        final body = jsonDecode(post.body) as Map<String, dynamic>;
        expect(body['title'], "Ada's birthday");
        expect(body['kind'], 'birthday');
        expect(body['allDay'], isTrue);
        expect(body['repeat'], 'yearly');
        expect(body['reminderMinutes'], -540);
        expect(body['start'], '2018-05-10T00:00:00.000Z');
        expect(body['end'], '2018-05-11T00:00:00.000Z');
      });

      testWidgets(
        '$name: saved birthday displays age and reopens the short form on tap',
        (tester) async {
          final birthYear = today.year - 8;
          final birthDay = DateTime.utc(birthYear, today.month, today.day);
          plumberSaved = {
            'owner': 'me',
            'mine': true,
            'forMe': true,
            'id': 1,
            'calendarId': 1,
            'title': "Ada's birthday",
            'notes': '',
            'location': '',
            'start': birthDay.toIso8601String(),
            'end': birthDay.add(const Duration(days: 1)).toIso8601String(),
            'allDay': true,
            'timeZone': '',
            'repeat': 'yearly',
            'reminderMinutes': -540,
            'colorIndex': 0,
            'kind': 'birthday',
          };
          await pumpCalendar(
            tester,
            AppRoutes.calendarView(CalendarView.day, date: today),
            size,
          );
          expect(find.text('Ada turns 8'), findsOneWidget);

          await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('event_details_edit')));
          await tester.pumpAndSettle();
          expect(find.text('Edit birthday'), findsOneWidget);
          expect(find.text('Ada'), findsOneWidget);
          expect(find.text('$birthYear'), findsOneWidget);
          expect(find.byKey(const ValueKey('event_location')), findsNothing);
          expect(find.byKey(const ValueKey('event_repeat_none')), findsNothing);
        },
      );
    }
  });

  group('undo a delete and Recently deleted (#4828)', () {
    Future<void> deletePlumber(WidgetTester tester) async {
      await tester.tap(find.text('Plumber visit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('event_details_delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('delete_event_confirm')));
      await tester.pumpAndSettle();
    }

    testWidgets('deleting shows "Deleted" with Undo and restores on tap', (
      tester,
    ) async {
      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week),
        const Size(1280, 800),
      );
      await deletePlumber(tester);

      expect(find.text('Deleted'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar_delete_undo')),
        findsOneWidget,
      );
      expect(find.text('Plumber visit'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('calendar_delete_undo')));
      await tester.pumpAndSettle();

      expect(
        requests.where(
          (r) =>
              r.method == 'POST' &&
              r.url.path == '$apiBasePath/calendar/events/1/restore',
        ),
        hasLength(1),
      );
      expect(find.text('Plumber visit'), findsOneWidget);
    });

    for (final (label, modifier) in [
      ('Ctrl+Z', LogicalKeyboardKey.controlLeft),
      ('Cmd+Z', LogicalKeyboardKey.metaLeft),
    ]) {
      testWidgets('$label undoes a delete', (tester) async {
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.week),
          const Size(1280, 800),
        );
        await deletePlumber(tester);
        expect(find.text('Plumber visit'), findsNothing);

        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();

        expect(
          requests.where(
            (r) =>
                r.method == 'POST' &&
                r.url.path == '$apiBasePath/calendar/events/1/restore',
          ),
          hasLength(1),
        );
        expect(find.text('Plumber visit'), findsOneWidget);
      });
    }

    for (final (label, size) in [
      ('wide', const Size(1280, 800)),
      ('narrow', narrowViewport),
    ]) {
      testWidgets('$label: Recently deleted opens from More and restores', (
        tester,
      ) async {
        plumberDeleted = true;
        deletedEvents = [
          {
            ...plumber(),
            'deletedAt': now
                .toUtc()
                .subtract(const Duration(hours: 1))
                .toIso8601String(),
            'deletedBy': 'sam',
          },
        ];

        await pumpCalendar(
          tester,
          AppRoutes.calendarView(
            size == narrowViewport ? CalendarView.list : CalendarView.week,
          ),
          size,
        );
        expect(find.text('Plumber visit'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('calendar_more')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('calendar_recently_deleted')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(CalendarDeletedEventsDialog), findsOneWidget);
        expect(
          find.text('Deleted events are kept for 30 days.'),
          findsOneWidget,
        );
        expect(find.text('Plumber visit'), findsOneWidget);
        expect(find.text('Deleted by sam · 1 hour ago'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('calendar_deleted_restore_1')),
        );
        await tester.pumpAndSettle();

        expect(
          requests.where(
            (r) =>
                r.method == 'POST' &&
                r.url.path == '$apiBasePath/calendar/events/1/restore',
          ),
          hasLength(1),
        );
        expect(
          find.text('Nothing deleted in the last 30 days.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('private events (#4840)', () {
    testWidgets(
      'shows lock icon on private event, shows Only you can see this in editor, and turns it off',
      (tester) async {
        plumberPrivate = true;
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day),
          const Size(1280, 800),
        );
        expect(
          find.byKey(ValueKey('calendar_private_1_$todayKey')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('calendar_private_2_$todayKey')),
          findsNothing,
        );

        await tester.tap(find.byKey(ValueKey('calendar_event_1_$todayKey')));
        await tester.pumpAndSettle();
        expect(find.text('Only you can see this'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();
        expect(find.text('Only you can see this'), findsOneWidget);
        expect(find.text('Only I can see this'), findsOneWidget);
        final toggle = find.byKey(const ValueKey('event_private'));
        expect(tester.widget<Switch>(toggle).value, isTrue);

        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_save')));
        await tester.pumpAndSettle();

        final put = requests.lastWhere(
          (r) =>
              r.method == 'PUT' &&
              r.url.path == '$apiBasePath/calendar/events/1',
        );
        final body = jsonDecode(put.body) as Map<String, dynamic>;
        expect(body['private'], isFalse);
        expect(
          find.byKey(ValueKey('calendar_private_1_$todayKey')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'hides privacy switch on another account event and disables it on unowned event',
      (tester) async {
        includeUnowned = true;
        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.day),
          const Size(1280, 800),
        );

        // Event 2 is owned by sam: privacy switch is hidden.
        await tester.tap(find.byKey(ValueKey('calendar_event_2_$todayKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('event_private')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('event_close')));
        await tester.pumpAndSettle();

        // Event 6 has no owner: privacy switch is disabled with note.
        await tester.tap(find.byKey(ValueKey('calendar_event_6_$todayKey')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('event_details_edit')));
        await tester.pumpAndSettle();
        final toggle = find.byKey(const ValueKey('event_private'));
        expect(toggle, findsOneWidget);
        expect(tester.widget<Switch>(toggle).onChanged, isNull);
        expect(
          find.text("Events with no owner can't be private."),
          findsOneWidget,
        );
      },
    );
  });

  group('calendar search (#4825)', () {
    final futureDay = CalendarDates.addDays(today, 10);
    final pastDay = CalendarDates.addDays(today, -15);
    final futureDayKey = CalendarDates.key(futureDay);
    final pastDayKey = CalendarDates.key(pastDay);

    Map<String, Object?> atDay(
      int id,
      String title,
      DateTime day,
      int hour, {
      String location = '',
    }) => {
      'owner': 'me',
      'mine': true,
      'id': id,
      'calendarId': 1,
      'title': title,
      'notes': '',
      'location': location,
      'start': DateTime(
        day.year,
        day.month,
        day.day,
        hour,
      ).toUtc().toIso8601String(),
      'end': DateTime(
        day.year,
        day.month,
        day.day,
        hour + 1,
      ).toUtc().toIso8601String(),
      'allDay': false,
      'timeZone': '',
      'repeat': 'none',
      'reminderMinutes': null,
      'colorIndex': 1,
    };

    for (final (name, size) in [
      ('wide', const Size(1280, 800)),
      ('narrow', narrowViewport),
    ]) {
      testWidgets(
        '$name: searches, groups results, keeps query in URL and jumps to day',
        (tester) async {
          searchResponder = (q) async => http.Response(
            jsonEncode({
              'results': [
                {
                  'event': atDay(
                    41,
                    'Boiler inspection',
                    futureDay,
                    14,
                    location: 'Basement',
                  ),
                  'nextOccurrence': null,
                  'previousOccurrence': null,
                },
                {
                  'event': atDay(
                    42,
                    'Boiler service',
                    pastDay,
                    10,
                    location: 'Utility room',
                  ),
                  'nextOccurrence': null,
                  'previousOccurrence': null,
                },
              ],
            }),
            200,
          );

          final router = await pumpCalendar(
            tester,
            AppRoutes.calendarView(CalendarView.week, date: today),
            size,
          );

          final searchButton = find.byKey(const ValueKey('calendar_search'));
          expect(searchButton, findsOneWidget);
          expect(
            tester.widget<QuarkBarIconButton>(searchButton).tooltip,
            'Search',
          );

          await tester.tap(searchButton);
          await tester.pumpAndSettle();

          await tester.enterText(
            find.byKey(const ValueKey('calendar_search_field')),
            'boiler',
          );
          await tester.pump();
          expect(
            router.routeInformationProvider.value.uri.queryParameters['q'],
            'boiler',
          );

          // Wait past the 300ms debounce.
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();

          expect(find.text('Coming up'), findsOneWidget);
          expect(find.text('Earlier'), findsOneWidget);
          expect(find.text('Boiler inspection'), findsOneWidget);
          expect(find.text('Basement'), findsOneWidget);
          expect(find.text('Boiler service'), findsOneWidget);
          expect(find.text('Utility room'), findsOneWidget);
          expect(
            find.textContaining(CalendarLabels.date(futureDay)),
            findsOneWidget,
          );
          expect(
            find.textContaining(CalendarLabels.date(pastDay)),
            findsOneWidget,
          );

          // Tapping a result closes search and navigates to its day.
          await tester.tap(
            find.byKey(ValueKey('calendar_search_result_42_$pastDayKey')),
          );
          await tester.pumpAndSettle();

          final landed = router.routeInformationProvider.value.uri;
          expect(landed.path, '/calendar/day');
          expect(landed.queryParameters['date'], pastDayKey);
          expect(landed.queryParameters['q'], isNull);
          expect(
            find.byKey(const ValueKey('calendar_search_field')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('restores search from URL query on reload', (tester) async {
      searchResponder = (q) async => http.Response(
        jsonEncode({
          'results': [
            {
              'event': atDay(
                51,
                'Eye appointment',
                futureDay,
                11,
                location: 'Clinic',
              ),
              'nextOccurrence': null,
              'previousOccurrence': null,
            },
          ],
        }),
        200,
      );

      await pumpCalendar(
        tester,
        AppRoutes.calendarView(CalendarView.week, date: today, query: 'eye'),
        const Size(1280, 800),
      );

      expect(
        find.byKey(const ValueKey('calendar_search_field')),
        findsOneWidget,
      );
      expect(find.text('Eye appointment'), findsOneWidget);
      expect(
        find.byKey(ValueKey('calendar_search_result_51_$futureDayKey')),
        findsOneWidget,
      );
    });

    testWidgets(
      'shows QuarkLoader while searching, empty copy, and Errors copy',
      (tester) async {
        final pending = Completer<http.Response>();
        searchResponder = (_) => pending.future;

        await pumpCalendar(
          tester,
          AppRoutes.calendarView(CalendarView.week, date: today),
          const Size(1280, 800),
        );

        await tester.tap(find.byKey(const ValueKey('calendar_search')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('calendar_search_field')),
          'nothing',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();

        expect(find.byType(QuarkLoader), findsOneWidget);

        pending.complete(http.Response(jsonEncode({'results': const []}), 200));
        await tester.pumpAndSettle();
        expect(find.text('No events match'), findsOneWidget);

        // Now trigger an error and check Errors.message copy.
        searchResponder = (_) async => http.Response('{"error":"boom"}', 500);
        await tester.enterText(
          find.byKey(const ValueKey('calendar_search_field')),
          'broken',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          find.text(
            Errors.message(
              ApiException(500, 'search the calendar'),
              'search the calendar',
            ),
          ),
          findsOneWidget,
        );
      },
    );
  });
}
