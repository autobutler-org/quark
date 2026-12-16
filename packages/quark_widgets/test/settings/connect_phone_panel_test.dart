import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _link = 'quark://app/add-quark?v=1&h=quark.local&c=abc';

Widget _panel({
  String? link = _link,
  Duration? remaining = const Duration(seconds: 95),
  bool isLoading = false,
  String? error,
  List<String>? log,
}) => SingleChildScrollView(
  child: ConnectPhonePanel(
    link: link,
    remaining: remaining,
    isLoading: isLoading,
    error: error,
    onNewCode: () => log?.add('new'),
  ),
);

void main() {
  testBothViewports('shows the code, the time left and the warning', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _panel(), size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('connect_phone_qr')), findsOneWidget);
    expect(find.text('Works once, for 1:35 more.'), findsOneWidget);
    expect(
      find.textContaining('Show this code only to your own phone.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('connect_phone_new_code')), findsNothing);
  });

  testBothViewports('takes the code away once it runs out', (
    tester,
    size,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(remaining: Duration.zero, log: log),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('connect_phone_qr')), findsNothing);
    expect(find.text('This code has run out.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connect_phone_new_code')));
    expect(log, ['new']);
  });

  testWidgets('shows a loader while the first code is on its way', (
    tester,
  ) async {
    await pumpAt(tester, _panel(link: null, remaining: null, isLoading: true));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('connect_phone_qr')), findsNothing);
    expect(find.byKey(const ValueKey('connect_phone_new_code')), findsNothing);
  });

  testWidgets('shows the error it is given and lets the user try again', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(
        link: null,
        remaining: null,
        error: 'Couldn’t make a code.',
        log: log,
      ),
    );

    expect(find.text('Couldn’t make a code.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connect_phone_new_code')));
    expect(log, ['new']);
  });
}
