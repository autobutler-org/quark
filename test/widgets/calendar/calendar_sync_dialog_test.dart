import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/models/calendar_link.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/calendar_sync_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The calendar sync dialog (#1151, #4872): the calendar link's state, making
/// and turning it off behind a question, the download and import buttons, and
/// the sentence when the link cannot load.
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
}
