import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/services/calendar_alerts_prefs.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/widgets/calendar/ask_for_calendar_alerts.dart';
import 'package:quark/widgets/calendar/calendar_event_editor_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #4845: the question before the phone's own, and the form's reminder line.
void main() {
  late StreamController<FileEvent> events;
  late bool allowed;
  late int asks;
  late CalendarAlertsState stored;

  CalendarAlertsController alerts() => CalendarAlertsController(
    isSupported: () => true,
    listEvents: (from, to) async => const [],
    areAllowed: () async => allowed,
    askPermission: () async {
      asks++;
      return allowed = true;
    },
    scheduleAlert: (alert) async {},
    cancelAlert: (id) async {},
    loadState: () async => stored,
    saveState: (state) async => stored = state,
    events: () => events.stream,
    session: () => ValueNotifier('token'),
  );

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    allowed = false;
    asks = 0;
    stored = CalendarAlertsPrefs.initial;
  });

  tearDown(() => events.close());

  Future<void> ask(WidgetTester tester, CalendarAlertsController c) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => askForCalendarAlerts(context, c),
              child: const Text('saved'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('saved'));
    await tester.pumpAndSettle();
  }

  testWidgets('Allow alerts brings up the phone question', (tester) async {
    final c = alerts();
    await tester.runAsync(c.start);
    await ask(tester, c);

    expect(find.text('Get alerts on this device?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_alerts_ask_confirm')));
    await tester.pumpAndSettle();

    expect(asks, 1);
    expect(c.phoneAlerts, CalendarPhoneAlerts.on);
    expect(c.shouldAsk, isFalse);
    c.dispose();
  });

  testWidgets('Not now turns alerts off for this phone', (tester) async {
    final c = alerts();
    await tester.runAsync(c.start);
    await ask(tester, c);

    await tester.tap(find.byKey(const ValueKey('calendar_alerts_ask_cancel')));
    await tester.pumpAndSettle();

    expect(asks, 0);
    expect(stored.enabled, isFalse);
    expect(c.phoneAlerts, CalendarPhoneAlerts.switchedOff);
    c.dispose();
  });

  testWidgets('does not ask once the phone has', (tester) async {
    stored = (enabled: true, asked: true, ids: const []);
    final c = alerts();
    await tester.runAsync(c.start);
    await ask(tester, c);

    expect(find.text('Get alerts on this device?'), findsNothing);
    c.dispose();
  });

  testWidgets('the form says what the phone does with a reminder', (
    tester,
  ) async {
    stored = (enabled: true, asked: true, ids: const []);
    final c = alerts();
    await tester.runAsync(c.start);
    final start = DateTime(2026, 12, 16, 15);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: CalendarEventEditorHost(
            editor: CalendarEditorController(
              draft: CalendarEventDraft(
                title: 'Dentist',
                start: start,
                end: start.add(const Duration(hours: 1)),
              ),
              save: (draft, {id, scope}) async {},
              delete: (id, {scope}) async {},
            ),
            alerts: c,
          ),
        ),
      ),
    );

    expect(find.text(CalendarPhoneAlerts.blocked.note), findsOneWidget);
    c.dispose();
  });
}
