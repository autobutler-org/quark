import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The banner says where the copy is in plain words and offers only the
/// action that fits.
void main() {
  testBothViewports('copying shows how far along it is', (tester, size) async {
    await pumpAt(
      tester,
      DriveRestoreStatusBanner(
        phase: DriveRestoreBannerPhase.copying,
        driveName: 'Backup A',
        progress: 0.4,
        onRetry: () {},
        onDismiss: () {},
      ),
      size: size,
    );

    expect(find.text('Copying your files back'), findsOneWidget);
    expect(find.textContaining('40% so far'), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const ValueKey('drive_restore_status_progress')),
    );
    expect(bar.value, 0.4);
    expect(
      find.byKey(const ValueKey('drive_restore_status_retry')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('drive_restore_status_dismiss')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });

  testBothViewports('an interrupted copy offers to carry on', (
    tester,
    size,
  ) async {
    var retries = 0;
    await pumpAt(
      tester,
      DriveRestoreStatusBanner(
        phase: DriveRestoreBannerPhase.interrupted,
        driveName: 'Backup A',
        error: "Couldn't carry on copying.",
        onRetry: () => retries++,
      ),
      size: size,
    );

    expect(find.text('Copying your files stopped'), findsOneWidget);
    expect(find.textContaining('Plug Backup A back in'), findsOneWidget);
    expect(find.text("Couldn't carry on copying."), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);

    await tester.tap(find.byKey(const ValueKey('drive_restore_status_retry')));
    expect(retries, 1);
  });

  testBothViewports('a finished copy gives the result and can be dismissed', (
    tester,
    size,
  ) async {
    var dismissed = 0;
    await pumpAt(
      tester,
      DriveRestoreStatusBanner(
        phase: DriveRestoreBannerPhase.done,
        driveName: 'Backup A',
        filesRestored: 4212,
        leftOut: const ['Photos'],
        onDismiss: () => dismissed++,
      ),
      size: size,
    );

    expect(find.text('Your files are back'), findsOneWidget);
    expect(find.text('4212 files came back from Backup A.'), findsOneWidget);
    expect(
      find.textContaining('The files from Photos were not copied'),
      findsOneWidget,
    );
    expect(find.textContaining('Backups are paused'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('drive_restore_status_progress')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);

    await tester.tap(
      find.byKey(const ValueKey('drive_restore_status_dismiss')),
    );
    expect(dismissed, 1);
  });
}
