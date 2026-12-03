import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// What one phone has safely on the Quark (#4166): the last backup, the
/// counts, the newest capture date, iCloud, the run line and the warning.
void main() {
  Future<void> pumpSummary(
    WidgetTester tester, {
    Size size = wideViewport,
    String lastBackup = '2 hours ago',
    int backedUp = 3398,
    int remaining = 2,
    DateTime? newestCapture,
    int waitingOnICloud = 0,
    String? status,
    bool isRunning = false,
    String? warning,
    bool isLoading = false,
  }) => pumpAt(
    tester,
    SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: PhoneBackupSummary(
        lastBackup: lastBackup,
        backedUp: backedUp,
        remaining: remaining,
        newestCapture: newestCapture,
        waitingOnICloud: waitingOnICloud,
        status: status,
        isRunning: isRunning,
        warning: warning,
        isLoading: isLoading,
      ),
    ),
    size: size,
  );

  testBothViewports('shows the last backup, the counts and the newest date', (
    tester,
    size,
  ) async {
    await pumpSummary(
      tester,
      size: size,
      newestCapture: DateTime(2026, 11, 24),
      waitingOnICloud: 5,
    );

    expect(find.text('2 hours ago'), findsOneWidget);
    expect(find.text('3,398'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('phone_backup_summary_newest_capture')),
        matching: find.textContaining('Nov 24'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('2026'), findsOneWidget);
    expect(find.text('Waiting on iCloud'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    expect(find.byKey(const ValueKey('phone_backup_warning')), findsNothing);
  });

  testBothViewports('hides iCloud and the newest date when there are none', (
    tester,
    size,
  ) async {
    await pumpSummary(tester, size: size);

    expect(
      find.byKey(const ValueKey('phone_backup_summary_icloud')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('phone_backup_summary_newest_capture')),
      findsNothing,
    );
  });

  testBothViewports('shows a long warning above the summary', (
    tester,
    size,
  ) async {
    const warning =
        "This phone hasn't backed up in 7 days. Open Quark on Wi-Fi to catch "
        'up.';
    await pumpSummary(tester, size: size, warning: warning);

    final row = find.byKey(const ValueKey('phone_backup_warning'));
    expect(row, findsOneWidget);
    expect(find.text(warning), findsOneWidget);
    expect(
      tester.getTopLeft(row).dy,
      lessThan(
        tester
            .getTopLeft(find.byKey(const ValueKey('phone_backup_summary')))
            .dy,
      ),
    );
  });

  testWidgets('a running backup shows its line with a loader', (tester) async {
    await pumpSummary(
      tester,
      status: 'Backing up 120 of 3,400',
      isRunning: true,
    );

    expect(find.text('Backing up 120 of 3,400'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('phone_backup_status')),
        matching: find.byType(QuarkLoader),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a finished backup shows its line without a loader', (
    tester,
  ) async {
    await pumpSummary(tester, status: 'Backed up just now');

    expect(find.text('Backed up just now'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testWidgets('loading shows a loader in place of the counts', (tester) async {
    await pumpSummary(tester, isLoading: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Last backup'), findsNothing);
  });

  testWidgets('reduced motion still shows the loader', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await pumpSummary(tester, status: 'Backing up', isRunning: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
  });
}
