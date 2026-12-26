import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The one-tap offer to back up a phone, on its own page (#5571).
void main() {
  testBothViewports('fits before backup is on', (tester, size) async {
    await pumpAt(
      tester,
      InvitationBackupStep(
        onEnableBackup: () {},
        onSkip: () {},
        onOpenPhotos: () {},
        backupError: 'Something went wrong.',
      ),
      size: size,
    );

    expect(find.text("Back up your phone's photos?"), findsOneWidget);
    expect(find.text('Something went wrong.'), findsOneWidget);
  });

  testWidgets('each button calls back', (tester) async {
    final calls = <String>[];
    Future<void> pump({required bool enabled}) => pumpAt(
      tester,
      InvitationBackupStep(
        backupEnabled: enabled,
        onEnableBackup: () => calls.add('enable'),
        onSkip: () => calls.add('skip'),
        onOpenPhotos: () => calls.add('photos'),
      ),
    );

    await pump(enabled: false);
    await tester.tap(find.text('Turn on photo backup'));
    await tester.tap(find.text('Not now'));
    await pump(enabled: true);
    await tester.tap(find.text('Go to Photos'));

    expect(calls, ['enable', 'skip', 'photos']);
  });
}
