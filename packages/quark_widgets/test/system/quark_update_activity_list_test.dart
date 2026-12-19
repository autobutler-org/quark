import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers [QuarkUpdateActivityList]: empty state, populated items with per-item
/// keys, all visual states, dark/light tokens, and narrow/wide viewports.
void main() {
  const sampleItems = [
    QuarkUpdateActivityItem(
      id: 10,
      title: 'Automatic update check',
      statusLabel: 'Update ready',
      state: QuarkUpdateState.updateReady,
      detail: 'Version v0.43.0 is ready on next restart.',
      timestampLabel: 'Dec 18, 2026 at 3:00 AM',
    ),
    QuarkUpdateActivityItem(
      id: 11,
      title: 'Manual update check',
      statusLabel: 'In progress',
      state: QuarkUpdateState.installing,
      detail: 'Checking for updates...',
      timestampLabel: 'Dec 18, 2026 at 10:15 AM',
    ),
    QuarkUpdateActivityItem(
      id: 12,
      title: 'Automatic update check',
      statusLabel: 'Returned to previous version',
      state: QuarkUpdateState.rolledBack,
      detail: "The last update didn't start properly.",
      timestampLabel: 'Dec 15, 2026 at 3:05 AM',
    ),
  ];

  testWidgets('renders empty state when there is no activity yet', (
    tester,
  ) async {
    await pumpAt(tester, const QuarkUpdateActivityList(items: []));
    expect(find.byKey(const ValueKey('updates_activity_list')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('updates_activity_empty')),
      findsOneWidget,
    );
    expect(find.text('No update checks yet.'), findsOneWidget);
  });

  testWidgets('emits one keyed row per item', (tester) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(
        child: QuarkUpdateActivityList(items: sampleItems),
      ),
    );
    expect(find.byKey(const ValueKey('updates_activity_empty')), findsNothing);
    for (final item in sampleItems) {
      expect(
        find.byKey(ValueKey('update_activity_${item.id}')),
        findsOneWidget,
      );
    }
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: status label color comes from tokens', (tester) async {
      await pumpAt(
        tester,
        const QuarkUpdateActivityList(
          items: [
            QuarkUpdateActivityItem(
              id: 1,
              title: 'Automatic update check',
              statusLabel: 'Up to date',
              state: QuarkUpdateState.upToDate,
              timestampLabel: 'Dec 18, 2026 at 3:00 AM',
            ),
          ],
        ),
        brightness: brightness,
      );

      final statusText = tester.widget<Text>(find.text('Up to date'));
      expect(statusText.style?.color, tokens.success);
      expect(tester.takeException(), isNull);
    });
  }

  testBothViewports('lays out cleanly with long copy', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkUpdateActivityList(
          items: [
            ...sampleItems,
            QuarkUpdateActivityItem(
              id: 99,
              title: 'Automatic update check during busy household window',
              statusLabel: 'Waiting for quiet time',
              state: QuarkUpdateState.deferred,
              detail:
                  'Quark was busy with uploads and backups so this check '
                      'waited until the next quiet hour. ' *
                  3,
              timestampLabel: 'Dec 17, 2026 at 3:30 AM',
            ),
          ],
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
