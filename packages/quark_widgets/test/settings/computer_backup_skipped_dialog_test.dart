import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import 'package:material_ui/material_ui.dart';

import '../support/pump.dart';

/// The files a computer's backup did not copy (#5574).
void main() {
  const items = [
    ComputerBackupSkippedItem(
      path: '/home/ada/Downloads/holiday.iso',
      reason: 'Too large to back up',
    ),
    ComputerBackupSkippedItem(
      path:
          '/home/ada/Documents/a folder with a long name/another one/'
          'A_very_long_file_name_that_would_never_fit_on_one_narrow_line.pdf',
      reason: "Quark couldn't open it. It will try again next time.",
    ),
  ];

  testBothViewports('lists each file, where it is and why', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ComputerBackupSkippedDialog(items: items, total: 2, onClose: () {}),
      size: size,
    );

    expect(find.text('holiday.iso'), findsOneWidget);
    expect(find.text('/home/ada/Downloads/holiday.iso'), findsOneWidget);
    expect(find.text('Too large to back up'), findsOneWidget);
    expect(find.textContaining('more.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says how many more there were, and closes', (tester) async {
    var closed = 0;
    await pumpAt(
      tester,
      ComputerBackupSkippedDialog(
        items: items,
        total: 12,
        onClose: () => closed++,
      ),
    );

    expect(find.text('And 10 more.'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('computer_backup_skipped_close')),
    );
    expect(closed, 1);
    expect(
      find.byKey(const ValueKey('computer_backup_skipped_retry')),
      findsNothing,
    );
  });

  testBothViewports('lists files deleted on the Quark, each with a button', (
    tester,
    size,
  ) async {
    final asked = <String>[];
    await pumpAt(
      tester,
      ComputerBackupSkippedDialog(
        title: 'Deleted on your Quark',
        items: items,
        total: 2,
        retryLabel: 'Back up all again',
        onRetry: () => asked.add('all'),
        retryItemLabel: 'Back up again',
        onRetryItem: asked.add,
        onClose: () {},
      ),
      size: size,
    );

    expect(find.text('Deleted on your Quark'), findsOneWidget);
    expect(find.text('Back up again'), findsNWidgets(2));
    await tester.tap(
      find.byKey(ValueKey('computer_backup_skipped_retry_${items.first.path}')),
    );
    await tester.tap(find.text('Back up all again'));
    expect(asked, [items.first.path, 'all']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offers to try them again', (tester) async {
    var retried = 0;
    await pumpAt(
      tester,
      ComputerBackupSkippedDialog(
        items: items,
        total: 2,
        onRetry: () => retried++,
        onClose: () {},
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('computer_backup_skipped_retry')),
    );
    expect(retried, 1);
  });
}
