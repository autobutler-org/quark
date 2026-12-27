import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The connection service panel, its dialog, and how an address is read
/// (#5660).
void main() {
  Finder key(String name) => find.byKey(ValueKey(name));

  group('ConnectionServiceAddress', () {
    const address = 'https://connect.example.org';

    test('reads an address however it was written', () {
      for (final raw in [
        address,
        ' $address/ ',
        'connect.example.org',
        'quark://app/settings/network?connect=https%3A%2F%2F${Uri.parse(address).host}',
      ]) {
        expect(ConnectionServiceAddress.parse(raw), address, reason: raw);
      }
      expect(
        ConnectionServiceAddress.parse('$address:8443/quark'),
        '$address:8443/quark',
      );
    });

    test('refuses what the Quark would refuse', () {
      for (final raw in [
        '',
        'http://connect.example.org',
        'https://',
        'https://user:pass@connect.example.org',
        '$address?key=1',
        '$address#key',
        'connect example org',
        'quark://app/settings/network',
      ]) {
        expect(ConnectionServiceAddress.parse(raw), isNull, reason: raw);
      }
    });
  });

  group('ConnectionServicePanel', () {
    testBothViewports('names the service and offers each change', (
      tester,
      size,
    ) async {
      final log = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: ConnectionServicePanel(
            kind: ConnectionServiceKind.ownNetwork,
            address: 'connect.example.org',
            onSwitch: () => log.add('switch'),
            onUseOwnNetwork: () => log.add('own_network'),
            onUseStandard: () => log.add('standard'),
            onSignIn: () => log.add('sign_in'),
          ),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('connect.example.org'), findsOneWidget);
      for (final name in ['switch', 'own_network', 'standard', 'sign_in']) {
        await tester.tap(key('connection_service_$name'));
      }
      expect(log, ['switch', 'own_network', 'standard', 'sign_in']);
    });

    testWidgets('has no way back to the service already in use', (
      tester,
    ) async {
      await pumpAt(
        tester,
        const ConnectionServicePanel(kind: ConnectionServiceKind.standard),
        size: wideViewport,
      );
      expect(find.text("Autobutler's service"), findsOneWidget);
      expect(key('connection_service_standard'), findsNothing);
      expect(key('connection_service_sign_in'), findsNothing);
    });

    testWidgets('is disabled while working', (tester) async {
      await pumpAt(
        tester,
        ConnectionServicePanel(
          kind: ConnectionServiceKind.custom,
          isWorking: true,
          onSwitch: () => fail('disabled'),
        ),
        size: wideViewport,
      );
      await tester.tap(key('connection_service_switch'), warnIfMissed: false);
      expect(find.byType(QuarkLoader), findsOneWidget);
    });
  });

  group('ConnectionServiceDialog', () {
    testBothViewports('sends a valid address and key', (tester, size) async {
      final sent = <(String?, String?)>[];
      await pumpAt(
        tester,
        ConnectionServiceDialog(
          isAway: true,
          error: 'It did not work.',
          onSubmit: (address, key) => sent.add((address, key)),
          onCancel: () {},
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(key('connection_service_away'), findsOneWidget);
      expect(find.text('It did not work.'), findsOneWidget);

      FilledButton confirm() =>
          tester.widget(key('connection_service_confirm'));
      expect(confirm().onPressed, isNull);
      await tester.enterText(
        key('connection_service_address'),
        'http://connect.example.org',
      );
      await tester.pump();
      expect(confirm().onPressed, isNull);

      await tester.enterText(
        key('connection_service_address'),
        'connect.example.org',
      );
      await tester.enterText(key('connection_service_key'), ' secret ');
      await tester.pump();
      confirm().onPressed!();
      expect(sent, [('https://connect.example.org', 'secret')]);
    });

    testWidgets('an own network needs no address', (tester) async {
      final sent = <(String?, String?)>[];
      await pumpAt(
        tester,
        ConnectionServiceDialog(
          isOwnNetwork: true,
          onSubmit: (address, key) => sent.add((address, key)),
          onCancel: () {},
        ),
        size: wideViewport,
      );
      await tester.tap(key('connection_service_confirm'));
      expect(sent, [(null, null)]);
    });
  });
}
