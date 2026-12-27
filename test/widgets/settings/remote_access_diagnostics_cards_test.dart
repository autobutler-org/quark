import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/remote_access_diagnostics_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/widgets/settings/quark_remote_access_diagnostics_card.dart';
import 'package:quark/widgets/settings/this_phone_diagnostics_card.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

const _lan = 'https://quark.local';
const _remote = 'http://100.64.0.7:80';

/// #3613: the remote access details for the Quark and for this phone, each
/// folded under "Details for support", at a narrow and a wide viewport.
void main() {
  const viewports = {'narrow': Size(360, 640), 'wide': Size(1280, 800)};

  Future<void> pump(WidgetTester tester, Widget child, Size size) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: child,
          ),
        ),
      ),
    );
  }

  ConnectionController phone({required Set<String> answering}) {
    final c = ConnectionController(
      activeHostChanges: ChangeNotifier(),
      probe: (address) async => answering.contains(address),
      readRemoteAccess: () async => const RemoteAccessStatus(
        enabled: true,
        connected: true,
        remoteUrl: _remote,
      ),
      activeHost: () =>
          HostEntry(name: 'Home', hostAddress: _lan, remoteAddress: _remote),
      saveRemoteAddress: (_, _) async {},
      saveSupportInfo: (_, _, _) async {},
      embeddedProxy: (_, {String host = ''}) async => null,
      hasOnDeviceNode: true,
      warmEmbeddedTunnel: (_, {String host = ''}) async {},
      watchEmbeddedTunnel: (_) {},
      pairDevice: () async => throw const ApiException(409, 'no household'),
      readPairing: (_) async => null,
      savePairing: (_, _) async {},
      clearPairing: (_) async {},
      readPause: (_) async => null,
      savePause: (_, _) async {},
      clearPause: (_) async {},
      nodeStatus: () async => const TunnelStatus(state: TunnelState.stopped),
    );
    addTearDown(c.dispose);
    return c;
  }

  for (final MapEntry(key: label, value: size) in viewports.entries) {
    testWidgets('this phone: every fact shows once opened ($label)', (
      tester,
    ) async {
      final c = phone(answering: {_lan});
      await tester.runAsync(c.check);
      await pump(
        tester,
        ThisPhoneDiagnosticsCard(appVersion: '1', connection: c),
        size,
      );

      expect(find.text('Set up on this phone'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('this_phone_remote_access_details')),
      );
      await tester.pumpAndSettle();

      for (final id in [
        'paired',
        'paused',
        're_pair',
        'last_pairing',
        'node',
        'route',
        'quark',
      ]) {
        expect(
          find.byKey(ValueKey('remote_access_diagnostic_$id')),
          findsOneWidget,
          reason: id,
        );
      }
      expect(find.text('Your home network'), findsOneWidget);
      expect(
        find.textContaining("Your Quark can't add this phone"),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('this phone: Test connection shows both checks ($label)', (
      tester,
    ) async {
      final c = phone(answering: {_lan});
      await pump(
        tester,
        ThisPhoneDiagnosticsCard(appVersion: '1', connection: c),
        size,
      );
      await tester.tap(
        find.byKey(const ValueKey('this_phone_remote_access_details')),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote_access_diagnostics_test')),
      );
      await tester.runAsync(c.testConnection);
      await tester.pumpAndSettle();

      expect(
        find.text('Your Quark answered on your home network'),
        findsOneWidget,
      );
      expect(find.text('No answer through remote access'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the Quark: opening reads, and enabled and connected are '
        'apart ($label)', (tester) async {
      var reads = 0;
      final c = RemoteAccessDiagnosticsController(
        getDiagnostics: ({bool test = false}) async {
          reads++;
          return RemoteAccessDiagnostics(
            requested: true,
            enabled: true,
            needsSetup: false,
            setUp: true,
            canPairDevices: true,
            connected: false,
            state: QuarkNodeState.failed,
            problem: 'couldNotStart',
            addressAssigned: false,
            checkedAt: DateTime.utc(2026, 12, 14),
            testAnswering: test ? false : null,
          );
        },
        quarkVersion: () async => '1.4.0',
      );
      addTearDown(c.dispose);
      await pump(
        tester,
        QuarkRemoteAccessDiagnosticsCard(controller: c, appVersion: '1'),
        size,
      );
      expect(reads, 0);
      await tester.tap(find.byKey(const ValueKey('remote_access_details')));
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(find.text('Turned on by an admin'), findsOneWidget);
      expect(find.text('Actually connected'), findsOneWidget);
      expect(find.text('Not working'), findsOneWidget);
      expect(find.textContaining('Restarting your Quark'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('remote_access_diagnostics_test')),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_diagnostics_test')),
      );
      await tester.pumpAndSettle();
      expect(reads, 2);
      expect(
        find.textContaining("Your Quark didn't answer on its remote address"),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Linux desktop diagnostics say "this computer"', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final c = phone(answering: {_lan});
    await tester.runAsync(c.check);
    await pump(
      tester,
      ThisPhoneDiagnosticsCard(appVersion: '1', connection: c),
      viewports['wide']!,
    );
    await tester.tap(
      find.byKey(const ValueKey('this_phone_remote_access_details')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Set up on this computer'), findsOneWidget);
    expect(find.text('Remote access on this computer'), findsOneWidget);
    expect(
      find.textContaining("Your Quark can't add this computer"),
      findsOneWidget,
    );
    expect(find.textContaining('this phone'), findsNothing);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
