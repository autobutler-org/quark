import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests for [CalendarDeletedEventsList] (#4828): retention notice, loading,
/// empty, error and populated states, Restore callback, keys, dark/light
/// tokens, and narrow/wide layout survival.
void main() {
  final now = DateTime(2026, 10, 8, 15);
  final sampleEvents = [
    CalendarDeletedEventItem(
      id: 10,
      title: 'Piano lesson',
      start: DateTime(2026, 10, 1, 16),
      end: DateTime(2026, 10, 1, 16, 45),
      repeat: CalendarRepeat.weekly,
      deletedAt: now.subtract(const Duration(hours: 2)),
      deletedBy: 'sam',
    ),
    CalendarDeletedEventItem(
      id: 11,
      title: 'School holiday',
      start: DateTime(2026, 10, 12),
      end: DateTime(2026, 10, 13),
      allDay: true,
      deletedAt: DateTime(2026, 10, 7, 9),
      deletedBy: 'ada',
    ),
  ];

  testWidgets('shows a loader while loading with no items yet', (tester) async {
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: const [],
        now: now,
        isLoading: true,
        onRestore: (_) {},
      ),
    );
    expect(find.text('Deleted events are kept for 30 days.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar_deleted_loading')),
      findsOneWidget,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Nothing deleted in the last 30 days.'), findsNothing);
  });

  testWidgets('shows the empty copy when nothing was deleted', (tester) async {
    await pumpAt(
      tester,
      CalendarDeletedEventsList(events: const [], now: now, onRestore: (_) {}),
    );
    expect(find.text('Deleted events are kept for 30 days.'), findsOneWidget);
    expect(find.text('Nothing deleted in the last 30 days.'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testWidgets('renders the caller error and invokes onRetry', (tester) async {
    var retries = 0;
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: const [],
        now: now,
        error: "Couldn't load recently deleted events.",
        onRetry: () => retries++,
        onRestore: (_) {},
      ),
    );
    expect(find.text("Couldn't load recently deleted events."), findsOneWidget);
    expect(find.text('Nothing deleted in the last 30 days.'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('calendar_deleted_retry')));
    await tester.pump();
    expect(retries, 1);
  });

  testWidgets('renders each row with title, when, who/when deleted, Restore '
      'and no delete forever button', (tester) async {
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: sampleEvents,
        now: now,
        onRestore: (_) {},
      ),
    );
    expect(find.text('Deleted events are kept for 30 days.'), findsOneWidget);
    expect(find.text('Piano lesson'), findsOneWidget);
    expect(
      find.text('Thu, Oct 1, 2026 · 4:00 – 4:45 PM · Every week'),
      findsOneWidget,
    );
    expect(find.text('Deleted by sam · 2 hours ago'), findsOneWidget);
    expect(find.text('School holiday'), findsOneWidget);
    expect(find.text('Mon, Oct 12, 2026'), findsOneWidget);
    expect(find.text('Deleted by ada · yesterday'), findsOneWidget);
    expect(find.text('Restore'), findsNWidgets(2));
    expect(find.textContaining('Delete forever'), findsNothing);
    expect(find.textContaining('Empty'), findsNothing);
  });

  testWidgets('emits every documented key for every item', (tester) async {
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: sampleEvents,
        now: now,
        onRestore: (_) {},
      ),
    );
    expect(
      find.byKey(const ValueKey('calendar_deleted_retention_notice')),
      findsOneWidget,
    );
    for (final event in sampleEvents) {
      expect(
        find.byKey(ValueKey('calendar_deleted_row_${event.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('calendar_deleted_restore_${event.id}')),
        findsOneWidget,
      );
    }
  });

  testWidgets('reports the id passed to onRestore exactly once', (
    tester,
  ) async {
    final restored = <int>[];
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: sampleEvents,
        now: now,
        onRestore: restored.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('calendar_deleted_restore_11')));
    await tester.pump();
    expect(restored, [11]);
  });

  testWidgets('disables Restore when onRestore is null or while restoring', (
    tester,
  ) async {
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: sampleEvents,
        now: now,
        onRestore: null,
      ),
    );
    final disabled = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('calendar_deleted_restore_10')),
    );
    expect(disabled.onPressed, isNull);

    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: sampleEvents,
        now: now,
        restoringIds: const {10},
        onRestore: (_) {},
      ),
    );
    final busy = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('calendar_deleted_restore_10')),
    );
    expect(busy.onPressed, isNull);
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: row surface and border come from QuarkTokens', (
      tester,
    ) async {
      await pumpAt(
        tester,
        CalendarDeletedEventsList(
          events: sampleEvents,
          now: now,
          onRestore: (_) {},
        ),
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      final box = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('calendar_deleted_row_10')),
      );
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.color, tokens.card);
      expect(decoration.border, Border.all(color: tokens.border));
    });
  }

  testBothViewports('lays out populated list cleanly', (tester, size) async {
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: sampleEvents,
        now: now,
        onRestore: (_) {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('survives long titles and a long list', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      CalendarDeletedEventsList(
        events: [
          for (var i = 0; i < 200; i++)
            CalendarDeletedEventItem(
              id: i,
              title: 'Family reunion dinner at the lake house ' * 5,
              start: DateTime(2026, 10, 1, 18),
              end: DateTime(2026, 10, 1, 21),
              deletedAt: now.subtract(Duration(hours: i)),
              deletedBy: 'very_long_household_member_name',
            ),
        ],
        now: now,
        onRestore: (_) {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
