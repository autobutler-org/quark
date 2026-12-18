import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/deleted_calendar_events_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/deleted_calendar_event.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/calendar_deleted_events_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Tests for [CalendarDeletedEventsDialog] (#4828): renders deleted events,
/// restores an item and shows confirmation or error feedback.
void main() {
  final now = DateTime(2026, 10, 8, 15);
  final sample = DeletedCalendarEvent(
    event: CalendarEvent(
      id: 7,
      title: 'Piano lesson',
      start: DateTime.utc(2026, 10, 1, 15),
      end: DateTime.utc(2026, 10, 1, 16),
    ),
    deletedAt: DateTime.utc(2026, 10, 8, 13),
    deletedBy: 'sam',
  );

  Future<void> pumpDialog(
    WidgetTester tester,
    DeletedCalendarEventsController controller,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: CalendarDeletedEventsDialog(controller: controller, now: now),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('lists deleted events and restores one with feedback', (
    tester,
  ) async {
    final restored = <int>[];
    final controller = DeletedCalendarEventsController(
      listDeleted: () async => [sample],
      restoreEvent: (id) async {
        restored.add(id);
        return sample.event;
      },
    );
    addTearDown(controller.dispose);
    await controller.load();
    await pumpDialog(tester, controller);

    expect(find.text('Recently deleted'), findsOneWidget);
    expect(find.text('Deleted events are kept for 30 days.'), findsOneWidget);
    expect(find.text('Piano lesson'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('calendar_deleted_restore_7')));
    await tester.pumpAndSettle();

    expect(restored, [7]);
    expect(find.text('Event restored'), findsOneWidget);
    expect(find.text('Nothing deleted in the last 30 days.'), findsOneWidget);
  });

  testWidgets('shows an Errors message when restore fails', (tester) async {
    final controller = DeletedCalendarEventsController(
      listDeleted: () async => [sample],
      restoreEvent: (_) async => throw const ApiException(500, 'restore'),
    );
    addTearDown(controller.dispose);
    await controller.load();
    await pumpDialog(tester, controller);

    await tester.tap(find.byKey(const ValueKey('calendar_deleted_restore_7')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        Errors.message(const ApiException(500, 'restore'), 'restore the event'),
      ),
      findsOneWidget,
    );
    expect(find.text('Piano lesson'), findsOneWidget);
  });

  testWidgets('shows load error and retries on tap', (tester) async {
    var attempts = 0;
    final controller = DeletedCalendarEventsController(
      listDeleted: () async {
        attempts++;
        if (attempts == 1) throw const ApiException(500, 'load');
        return const [];
      },
      restoreEvent: (_) async => sample.event,
    );
    addTearDown(controller.dispose);
    await controller.load();
    await pumpDialog(tester, controller);

    expect(
      find.text(
        Errors.message(
          const ApiException(500, 'load'),
          'load recently deleted events',
        ),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('calendar_deleted_retry')));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Nothing deleted in the last 30 days.'), findsOneWidget);
  });
}
