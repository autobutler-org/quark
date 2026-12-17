import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/new_event_reminders_controller.dart';
import 'package:quark/widgets/settings/new_event_reminder_setting_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings choice of a new calendar event's reminder (#4850).
void main() {
  const timed = ValueKey('settings_new_event_reminder_timed');
  const allDay = ValueKey('settings_new_event_reminder_all_day');

  Future<void> pump(
    WidgetTester tester,
    NewEventRemindersController controller,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NewEventReminderSettingSection(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the account choice and saves a pick', (tester) async {
    Map<String, dynamic> stored = {
      'newEventReminders': {'timed': 15, 'allDay': null},
    };
    final controller = NewEventRemindersController(
      loadMySettings: () async => stored,
      updateMySettings: (change) async => stored = change(stored),
    );
    await pump(tester, controller);

    expect(find.text('15 min before'), findsOneWidget);
    await tester.tap(find.byKey(allDay));
    await tester.pumpAndSettle();
    await tester.tap(find.text('On the day, 9 AM').last);
    await tester.pumpAndSettle();

    expect(stored['newEventReminders'], {'timed': 15, 'allDay': -540});
    expect(find.text('On the day, 9 AM'), findsOneWidget);
  });

  testWidgets('a failed load leaves the dropdowns off and says so', (
    tester,
  ) async {
    final controller = NewEventRemindersController(
      loadMySettings: () async => throw Exception('offline'),
    );
    await pump(tester, controller);

    expect(
      tester.widget<QuarkDropdownField<String>>(find.byKey(timed)).onChanged,
      isNull,
    );
    expect(
      find.byKey(const ValueKey('settings_new_event_reminder_error')),
      findsOneWidget,
    );
  });

  // #4857: the switch for everyone's reminders reads and saves the account's
  // choice beside the new-event reminders.
  testWidgets('turns on reminders about everyone\'s events', (tester) async {
    Map<String, dynamic> stored = {};
    final controller = NewEventRemindersController(
      loadMySettings: () async => stored,
      updateMySettings: (change) async => stored = change(stored),
    );
    await pump(tester, controller);

    const toggle = ValueKey('settings_remind_everyone');
    await tester.ensureVisible(find.byKey(toggle));
    expect(tester.widget<SettingsRow>(find.byKey(toggle)).value, isFalse);
    await tester.tap(find.byKey(toggle));
    await tester.pumpAndSettle();

    expect(stored['calendarRemindEveryone'], isTrue);
    expect(tester.widget<SettingsRow>(find.byKey(toggle)).value, isTrue);
  });
}
