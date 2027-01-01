// cspell:ignore EFGH IJKL MNOP

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _info = ConnectDeviceInfo(
  address: 'https://quark.local',
  fingerprint: 'ABCD-EFGH-IJKL-MNOP',
  pairingLink: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
  appLink: 'quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP',
);

Widget _panel({
  ConnectDeviceInfo? info = _info,
  bool isLoading = false,
  String? error,
  List<String>? log,
  String? copyUnavailableReason,
  bool withGetApp = true,
}) => SingleChildScrollView(
  child: ConnectDevicePanel(
    info: info,
    isLoading: isLoading,
    error: error,
    onRetry: () => log?.add('retry'),
    onCopy: (text) async => log?.add('copy $text'),
    copyUnavailableReason: copyUnavailableReason,
    onGetApp: withGetApp ? () => log?.add('get app') : null,
  ),
);

void main() {
  testWidgets('shows the address, the code, the link and the ID', (
    tester,
  ) async {
    await pumpAt(tester, _panel());

    expect(find.text('Your Quark is at'), findsOneWidget);
    expect(find.text('https://quark.local'), findsOneWidget);
    expect(find.text(_info.pairingLink), findsOneWidget);
    expect(find.text('ABCD-EFGH-IJKL-MNOP'), findsOneWidget);
    final code = tester.widget<QuarkQrCode>(
      find.byKey(const ValueKey('connect_device_qr')),
    );
    expect(code.data, _info.appLink);
    expect(find.textContaining('Don’t sign in'), findsOneWidget);
  });

  testWidgets(
    'the code opens the app and the web link stays written out (#6091)',
    (tester) async {
      await pumpAt(tester, _panel());

      final code = tester.widget<QuarkQrCode>(
        find.byKey(const ValueKey('connect_device_qr')),
      );
      expect(code.data, startsWith('quark://app/connect?'));
      expect(code.data, isNot(contains('c=')));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('connect_device_link')),
          matching: find.text(_info.pairingLink),
        ),
        findsOneWidget,
      );
      expect(find.text(_info.appLink), findsNothing);
      expect(
        find.textContaining('Scan with the Quark app on your phone.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Get it here opens where to get the app', (tester) async {
    final log = <String>[];
    await pumpAt(tester, _panel(log: log));

    expect(find.textContaining('No app yet?'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('connect_device_get_app')),
    );
    await tester.tap(find.byKey(const ValueKey('connect_device_get_app')));
    expect(log, ['get app']);
  });

  testWidgets('leaves Get it here out without onGetApp', (tester) async {
    await pumpAt(tester, _panel(withGetApp: false));

    expect(find.byKey(const ValueKey('connect_device_get_app')), findsNothing);
    expect(find.textContaining('No app yet?'), findsNothing);
    expect(find.text('Scan with the Quark app on your phone.'), findsOneWidget);
  });

  testWidgets('copies the address, the link and the household note', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(tester, _panel(log: log));

    for (final key in [
      'connect_device_address_copy',
      'connect_device_link_copy',
      'connect_device_note_copy',
    ]) {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byKey(const ValueKey('copy_button')),
        ),
      );
    }
    expect(log, [
      'copy https://quark.local',
      'copy ${_info.pairingLink}',
      'copy ${ConnectDevicePanel.householdNote(_info)}',
    ]);
  });

  test('the household note names the address and the ID', () {
    final note = ConnectDevicePanel.householdNote(_info);
    expect(note, contains('https://quark.local'));
    expect(note, contains('ABCD-EFGH-IJKL-MNOP'));
    expect(note, isNot(contains('connect?id=')));
  });

  testWidgets('copy buttons are off when the clipboard is', (tester) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(log: log, copyUnavailableReason: 'Copying needs HTTPS'),
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('connect_device_address_copy')),
        matching: find.byKey(const ValueKey('copy_button')),
      ),
    );
    expect(log, isEmpty);
  });

  testWidgets('shows a loader while it loads', (tester) async {
    await pumpAt(tester, _panel(info: null, isLoading: true));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byType(QuarkQrCode), findsNothing);
  });

  testWidgets('shows the error with a retry', (tester) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(info: null, error: 'Couldn’t load it.', log: log),
    );

    expect(find.text('Couldn’t load it.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connect_device_retry')));
    expect(log, ['retry']);
  });

  testBothViewports('fits a phone and a wide window', (tester, size) async {
    for (final panel in [
      _panel(),
      _panel(info: null, isLoading: true),
      _panel(info: null, error: 'Couldn’t load it.'),
    ]) {
      await pumpAt(tester, panel, size: size);
      expect(tester.takeException(), isNull);
    }
  });
}
