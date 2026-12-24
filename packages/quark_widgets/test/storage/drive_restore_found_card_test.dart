import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The card names the drive, offers the restore in plain words, and says why
/// a drive that cannot restore cannot.
void main() {
  testBothViewports('offers to restore from the drive', (tester, size) async {
    var restores = 0;
    await pumpAt(
      tester,
      DriveRestoreFoundCard(
        driveName: 'Backup A',
        lastBackup: 'Nov 2, 2026',
        onRestore: () => restores++,
      ),
      size: size,
    );

    expect(find.text('We found a backup drive'), findsOneWidget);
    expect(find.textContaining('last backed up Nov 2, 2026'), findsOneWidget);
    expect(find.text('Restore everything from this drive'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);

    await tester.tap(find.byKey(const ValueKey('drive_restore_found_restore')));
    expect(restores, 1);
  });

  testBothViewports('a drive that cannot restore says why', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      DriveRestoreFoundCard(
        id: 'old',
        driveName: 'Old backup',
        unavailableReason: 'Only the Quark that wrote this drive can open it.',
        onRestore: () => fail('a drive with a reason offers no restore'),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('drive_restore_found_old_reason')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('drive_restore_found_old_restore')),
      findsNothing,
    );
    expect(find.textContaining('last backed up'), findsNothing);
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });
}
