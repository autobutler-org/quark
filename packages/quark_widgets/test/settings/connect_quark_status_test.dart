import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

Widget _status(ConnectQuarkStep step, {String? error, List<String>? log}) =>
    ConnectQuarkStatus(
      step: step,
      quarkName: 'quark',
      error: error,
      onSignIn: () => log?.add('sign in'),
      onClose: () => log?.add('close'),
    );

void main() {
  testBothViewports('says it is connecting, with no way to tap away', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _status(ConnectQuarkStep.connecting), size: size);

    expect(tester.takeException(), isNull);
    expect(find.text('Connecting to quark'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });

  testBothViewports('sends the person to sign in when the code did not', (
    tester,
    size,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _status(
        ConnectQuarkStep.signIn,
        error: 'That code has run out.',
        log: log,
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('quark is saved'), findsOneWidget);
    expect(find.text('That code has run out.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connect_quark_sign_in')));
    expect(log, ['sign in']);
  });

  testWidgets('says why it failed and closes', (tester) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _status(ConnectQuarkStep.failed, error: 'Couldn’t reach it.', log: log),
    );

    expect(find.text('Couldn’t connect'), findsOneWidget);
    expect(find.text('Couldn’t reach it.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connect_quark_close')));
    expect(log, ['close']);
  });

  testWidgets('names no Quark when the code named none', (tester) async {
    await pumpAt(
      tester,
      ConnectQuarkStatus(
        step: ConnectQuarkStep.connecting,
        onSignIn: () {},
        onClose: () {},
      ),
    );

    expect(find.text('Connecting to your Quark'), findsOneWidget);
  });
}
