import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

Widget _prompt(
  DisplaySignInStatus status, {
  String? error,
  List<String>? log,
  bool shared = false,
  bool unlock = false,
}) => DisplaySignInPrompt(
  status: status,
  error: error,
  shared: shared,
  unlock: unlock,
  onApprove: () => log?.add('approve'),
  onCancel: () => log?.add('cancel'),
  onDone: () => log?.add('done'),
);

void main() {
  testWidgets('asks first, says what the screen can do, and calls back', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(tester, _prompt(DisplaySignInStatus.ready, log: log));

    expect(find.text('Sign in the screen?'), findsOneWidget);
    expect(
      find.textContaining(
        'show your photo albums and your own calendar events, and see what '
        'you’re playing and control it: play, pause or skip to the next song.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('View-only'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_approve')));
    await tester.tap(find.byKey(const ValueKey('display_sign_in_cancel')));
    expect(log, ['approve', 'cancel']);
  });

  testWidgets('cannot be tapped twice while the approval is on its way', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(tester, _prompt(DisplaySignInStatus.approving, log: log));

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_approve')));
    await tester.tap(find.byKey(const ValueKey('display_sign_in_cancel')));
    expect(log, isEmpty);
  });

  testWidgets('says it worked, with one way out', (tester) async {
    final log = <String>[];
    await pumpAt(tester, _prompt(DisplaySignInStatus.done, log: log));

    expect(find.text('The screen is signed in'), findsOneWidget);
    expect(
      find.textContaining(
        'choose Sign out, and scan the QR code it shows with this phone.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('display_sign_in_approve')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_done')));
    expect(log, ['done']);
  });

  testWidgets('shows the error it is given, and closes', (tester) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _prompt(DisplaySignInStatus.failed, error: 'The code ran out.', log: log),
    );

    expect(find.text('The code ran out.'), findsOneWidget);
    expect(find.byKey(const ValueKey('display_sign_in_approve')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_cancel')));
    expect(log, ['cancel']);
  });

  testBothViewports('fits a phone and a wide window', (tester, size) async {
    for (final unlock in [false, true]) {
      for (final status in DisplaySignInStatus.values) {
        await pumpAt(
          tester,
          _prompt(status, error: 'Something went wrong.', unlock: unlock),
          size: size,
        );
        expect(tester.takeException(), isNull, reason: '$status $unlock');
      }
    }
    // The longest copy: a shared screen that can also control the music.
    await pumpAt(
      tester,
      _prompt(DisplaySignInStatus.ready, shared: true),
      size: size,
    );
    expect(tester.takeException(), isNull, reason: 'shared');
  });

  // #4722: a frame asks a phone before it changes album or signs out.
  testWidgets('asks to unlock a screen in plain words, and calls back', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _prompt(DisplaySignInStatus.ready, unlock: true, log: log),
    );

    expect(find.text('Unlock the screen?'), findsOneWidget);
    expect(find.textContaining('choose another album or sign'), findsOneWidget);
    expect(
      find.textContaining('Say yes only if that’s you or someone you trust.'),
      findsOneWidget,
    );
    expect(find.textContaining('show your photo albums'), findsNothing);
    expect(find.text('Unlock the screen'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_approve')));
    expect(log, ['approve']);

    await pumpAt(tester, _prompt(DisplaySignInStatus.done, unlock: true));
    expect(find.text('The screen is unlocked'), findsOneWidget);

    await pumpAt(tester, _prompt(DisplaySignInStatus.failed, unlock: true));
    expect(find.text('The screen isn’t unlocked'), findsOneWidget);
  });

  // #3438: on a screen several people use, the phone says who can see what.
  testWidgets('says others may use a shared screen, and only then', (
    tester,
  ) async {
    await pumpAt(tester, _prompt(DisplaySignInStatus.ready));
    expect(find.textContaining('anyone in front of it'), findsNothing);

    await pumpAt(tester, _prompt(DisplaySignInStatus.ready, shared: true));
    expect(find.textContaining('show your photo albums'), findsOneWidget);
    expect(
      find.textContaining(
        'Other people can sign this screen in too, and anyone in front of it '
        'can show your albums and calendar and control what you’re playing.',
      ),
      findsOneWidget,
    );
  });
}
