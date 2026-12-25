import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The off-site copy card: the lines it was given, a button per callback,
/// and the loader and error cases, at both viewports.
void main() {
  testBothViewports('shows only Set up for a Quark with no bucket', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      OffsiteBackupCard(
        headline: 'Not set up',
        detail: 'Keep a locked copy somewhere other than your home.',
        onSetUp: () {},
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.text('Not set up'), findsOneWidget);
    expect(find.byKey(const ValueKey('offsite_backup_detail')), findsOneWidget);
    expect(find.byKey(const ValueKey('offsite_backup_set_up')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('offsite_backup_back_up_now')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('offsite_backup_change')), findsNothing);
    expect(find.byKey(const ValueKey('offsite_backup_turn_off')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('fits a long failure with every action', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      OffsiteBackupCard(
        headline: 'The copy has stopped since Tuesday, December 1',
        detail:
            'Your storage provider did not accept the keys. Choose Change '
            'and enter them again, or make new keys with your provider.',
        tone: OffsiteBackupTone.problem,
        error: 'Couldn\'t start the copy. Try again in a moment.',
        onBackUpNow: () {},
        onChange: () {},
        onTurnOff: () {},
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('offsite_backup_error')), findsOneWidget);
    expect(find.byKey(const ValueKey('offsite_backup_set_up')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each button calls its callback', (tester) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      OffsiteBackupCard(
        headline: 'Last copy: today at 3:12 AM',
        tone: OffsiteBackupTone.good,
        onBackUpNow: () => calls.add('now'),
        onChange: () => calls.add('change'),
        onTurnOff: () => calls.add('off'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('offsite_backup_back_up_now')));
    await tester.tap(find.byKey(const ValueKey('offsite_backup_change')));
    await tester.tap(find.byKey(const ValueKey('offsite_backup_turn_off')));
    expect(calls, ['now', 'change', 'off']);
    expect(find.byKey(const ValueKey('offsite_backup_detail')), findsNothing);
  });

  testWidgets('is a loader before the first answer', (tester) async {
    await pumpAt(tester, const OffsiteBackupCard(isLoading: true));

    expect(
      find.byKey(const ValueKey('offsite_backup_loading')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('offsite_backup_headline')), findsNothing);
  });

  testWidgets('shows the error it was given when nothing loaded', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const OffsiteBackupCard(error: 'Couldn\'t load the off-site copy.'),
    );

    expect(find.text('Couldn\'t load the off-site copy.'), findsOneWidget);
    expect(find.byKey(const ValueKey('offsite_backup_loading')), findsNothing);
  });

  testWidgets('shows a small loader while copying', (tester) async {
    await pumpAt(
      tester,
      const OffsiteBackupCard(headline: 'Copying now', isCopying: true),
    );

    expect(
      find.byKey(const ValueKey('offsite_backup_copying')),
      findsOneWidget,
    );
  });
}
