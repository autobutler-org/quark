import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_config.dart';
import 'package:quark/widgets/system/network_tab.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show ConnectionServiceDialog, ConnectionServicePanel;

import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/unreachable_quark.dart';
import '../../support/secure_storage.dart';

/// System's Network tab (#4152), which took over remote access from Settings.
///
/// #1815: remote access being switched on and the node being on the tailnet
/// are separate facts, and the section shows which one the Quark is in.
/// #2857: setup is a sheet, and turning it off for everyone is confirmed.
void main() {
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  late HttpOverrides? priorOverrides;

  Future<void> reset() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.setSessionToken(null);
    settings.isAdmin.value = false;
  }

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await reset();
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    await reset();
  });

  /// How many times the page has read the remote-access status.
  var statusReads = 0;

  /// The non-GET requests the page sent to the remote-access route.
  final changes = <String>[];

  /// Answers the remote-access status with [status], read afresh on every
  /// request so a test can change it mid-flight; every other section's
  /// request gets a 404 it can fail on.
  ///
  /// Signs in as an admin unless [isAdmin] is false: turning remote access on
  /// and off is admin-only (#1899).
  Future<void> pumpWithStatus(
    WidgetTester tester,
    Map<String, dynamic> status, {
    bool isAdmin = true,
    String? connectionService,
  }) async {
    statusReads = 0;
    changes.clear();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.url.path != '$apiBasePath/settings/remote-access') {
        return http.Response('', 404);
      }
      switch (request.method) {
        case 'POST':
          changes.add('POST');
          status['enabled'] = true;
          status['needsSetup'] = false;
        case 'DELETE':
          changes.add('DELETE');
          status
            ..['enabled'] = false
            ..['connected'] = false
            ..remove('error');
        default:
          statusReads++;
      }
      return http.Response(jsonEncode(status), 200);
    });
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-session');
    settings.isAdmin.value = isAdmin;

    setViewport(tester, const Size(1200, 2400));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NetworkTab(connectionService: connectionService)),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// Lets the page's loaders and polls run without settling: a loader on
  /// screen never stops animating.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  // #2358: the Quark enrolls itself as its own household, so an admin is
  // offered setup.
  // #3611: after an upgrade the stored flag can be on without enrollment.
  // Settings offers the setup sheet and does not turn remote access on.
  testWidgets('a stale on flag opens setup and does not turn it on', (
    tester,
  ) async {
    await pumpWithStatus(tester, {
      'enabled': true,
      'connected': true,
      'needsSetup': true,
      'remoteUrl': 'http://100.64.0.7:80',
    });
    await settle(tester);

    expect(find.byKey(const ValueKey('remote_access_switch')), findsNothing);
    expect(find.byKey(const ValueKey('remote_access_status_on')), findsNothing);
    expect(
      find.byKey(const ValueKey('remote_access_setup_turn_on')),
      findsOneWidget,
    );
    expect(changes, isEmpty);

    await tester.ensureVisible(
      find.byKey(const ValueKey('remote_access_setup_turn_on')),
    );
    await tester.tap(find.byKey(const ValueKey('remote_access_setup_turn_on')));
    await settle(tester);
    expect(changes, ['POST']);
  });

  testWidgets('a stale on flag tells a non-admin to ask an admin', (
    tester,
  ) async {
    await pumpWithStatus(tester, {
      'enabled': true,
      'connected': true,
      'needsSetup': true,
    }, isAdmin: false);
    await settle(tester);

    expect(find.byKey(const ValueKey('remote_access_switch')), findsNothing);
    expect(
      find.byKey(const ValueKey('remote_access_setup_turn_on')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('remote_access_member_note')),
      findsOneWidget,
    );
    expect(changes, isEmpty);
  });

  testWidgets('offers an admin setup', (tester) async {
    await pumpWithStatus(tester, {'enabled': false, 'connected': false});

    expect(find.byKey(const ValueKey('remote_access_set_up')), findsOneWidget);
  });

  testWidgets('tells a non-admin who can turn it on', (tester) async {
    await pumpWithStatus(tester, {
      'enabled': false,
      'connected': false,
    }, isAdmin: false);

    expect(find.byKey(const ValueKey('remote_access_set_up')), findsNothing);
    expect(
      find.byKey(const ValueKey('remote_access_member_note')),
      findsOneWidget,
    );
  });

  testWidgets('offers a non-admin no way to turn it off', (tester) async {
    await pumpWithStatus(tester, {
      'enabled': true,
      'connected': true,
    }, isAdmin: false);

    expect(
      find.byKey(const ValueKey('remote_access_status_on')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('remote_access_switch')))
          .onChanged,
      isNull,
    );
  });

  testWidgets('shows connecting while on but not on the tailnet', (
    tester,
  ) async {
    await pumpWithStatus(tester, {'enabled': true, 'connected': false});

    expect(find.text('Connecting…'), findsOneWidget);
    expect(find.byKey(const ValueKey('remote_access_status_on')), findsNothing);
    expect(find.byKey(const ValueKey('remote_access_switch')), findsOneWidget);
  });

  testWidgets('shows a failed start without its diagnostic', (tester) async {
    await pumpWithStatus(tester, {
      'enabled': true,
      'connected': false,
      'error': 'failed to start tsnet: listen tcp: address in use',
    });

    expect(find.text(Errors.remoteAccessFailing), findsOneWidget);
    expect(find.text(Errors.remoteAccessFailingSteps.first), findsOneWidget);
    expect(find.textContaining('tsnet'), findsNothing);
    expect(find.text('Connecting…'), findsNothing);
    expect(
      find.byKey(const ValueKey('remote_access_try_again')),
      findsOneWidget,
    );
  });

  testWidgets('Try again turns it on again', (tester) async {
    await pumpWithStatus(tester, {
      'enabled': true,
      'connected': false,
      'error': 'failed to start tsnet',
    });

    await tester.ensureVisible(
      find.byKey(const ValueKey('remote_access_try_again')),
    );
    await tester.tap(find.byKey(const ValueKey('remote_access_try_again')));
    await settle(tester);

    expect(changes, ['POST']);
  });

  // #2857: the address is for the app's own routing (#1880), not for people.
  testWidgets('says it is on, without the address, once connected', (
    tester,
  ) async {
    await pumpWithStatus(tester, {
      'enabled': true,
      'connected': true,
      'remoteUrl': 'http://100.64.0.7:80',
    });

    expect(
      find.byKey(const ValueKey('remote_access_status_on')),
      findsOneWidget,
    );
    expect(find.text('Reachable away from home'), findsOneWidget);
    expect(find.text('http://100.64.0.7:80'), findsNothing);
  });

  testWidgets('polls while connecting and stops once connected', (
    tester,
  ) async {
    final status = <String, dynamic>{'enabled': true, 'connected': false};
    await pumpWithStatus(tester, status);
    expect(find.text('Connecting…'), findsOneWidget);

    status
      ..['connected'] = true
      ..['remoteUrl'] = 'http://100.64.0.7:80';
    await tester.pump(RemoteAccessConfig.statusPollInterval);
    await tester.pump();

    expect(
      find.byKey(const ValueKey('remote_access_status_on')),
      findsOneWidget,
    );

    final readsWhenConnected = statusReads;
    await tester.pump(RemoteAccessConfig.statusPollInterval * 3);
    expect(statusReads, readsWhenConnected);
  });

  testWidgets('does not poll while remote access is off', (tester) async {
    await pumpWithStatus(tester, {'enabled': false, 'connected': false});

    final reads = statusReads;
    await tester.pump(RemoteAccessConfig.statusPollInterval * 3);
    expect(statusReads, reads);
  });

  testWidgets('the setup sheet follows the Quark from intro to done', (
    tester,
  ) async {
    final status = <String, dynamic>{'enabled': false, 'connected': false};
    await pumpWithStatus(tester, status);

    await tester.tap(find.byKey(const ValueKey('remote_access_set_up')));
    await settle(tester);
    expect(find.text('Turn on remote access'), findsWidgets);

    await tester.ensureVisible(
      find.byKey(const ValueKey('remote_access_setup_turn_on')),
    );
    await tester.tap(find.byKey(const ValueKey('remote_access_setup_turn_on')));
    await settle(tester);
    expect(changes, ['POST']);
    expect(find.text('Setting up remote access'), findsOneWidget);

    status['connected'] = true;
    await tester.pump(RemoteAccessConfig.statusPollInterval);
    await settle(tester);
    expect(
      find.byKey(const ValueKey('remote_access_setup_done')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('remote_access_setup_done')));
    await settle(tester);
    expect(
      find.byKey(const ValueKey('remote_access_setup_done')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('remote_access_status_on')),
      findsOneWidget,
    );
  });

  testWidgets('the setup sheet closes on a failure', (tester) async {
    final status = <String, dynamic>{'enabled': false, 'connected': false};
    await pumpWithStatus(tester, status);

    await tester.tap(find.byKey(const ValueKey('remote_access_set_up')));
    await settle(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('remote_access_setup_turn_on')),
    );
    await tester.tap(find.byKey(const ValueKey('remote_access_setup_turn_on')));
    await settle(tester);

    status['error'] = 'tsnet: key rejected';
    await tester.pump(RemoteAccessConfig.statusPollInterval);
    await settle(tester);

    expect(find.text('Setting up remote access'), findsNothing);
    expect(find.text(Errors.remoteAccessFailing), findsOneWidget);
  });

  testWidgets('turning it off is confirmed first', (tester) async {
    await pumpWithStatus(tester, {'enabled': true, 'connected': true});

    await tester.tap(find.byKey(const ValueKey('remote_access_switch')));
    await settle(tester);
    expect(find.text('Turn off remote access for everyone?'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('remote_access_turn_off_cancel')),
    );
    await settle(tester);
    expect(changes, isEmpty);
    expect(
      find.byKey(const ValueKey('remote_access_status_on')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('remote_access_switch')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('remote_access_turn_off_confirm')),
    );
    await settle(tester);
    expect(changes, ['DELETE']);
    expect(find.byKey(const ValueKey('remote_access_set_up')), findsOneWidget);
  });

  testWidgets(
    'multi-instance mode explains remote access is unavailable and hides diagnostics',
    (tester) async {
      await pumpWithStatus(tester, {
        'available': false,
        'reason': 'multi_instance',
        'enabled': false,
        'connected': false,
      });

      expect(
        find.byKey(const ValueKey('remote_access_unavailable')),
        findsOneWidget,
      );
      expect(
        find.text(Errors.remoteAccessUnavailable('multi_instance')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('remote_access_set_up')), findsNothing);
      expect(find.byKey(const ValueKey('remote_access_details')), findsNothing);
      expect(changes, isEmpty);
    },
  );

  group('connection service (#5660)', () {
    Map<String, dynamic> custom() => {
      'enabled': true,
      'connected': true,
      'mode': 'custom_headscale',
      'controlUrl': 'https://connect.example.org',
    };

    testWidgets('an admin sees which one is in use', (tester) async {
      await pumpWithStatus(tester, custom());
      expect(find.text('connect.example.org'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('connection_service_switch')),
        findsOneWidget,
      );
    });

    testWidgets('a member sees nothing', (tester) async {
      await pumpWithStatus(tester, custom(), isAdmin: false);
      expect(find.byType(ConnectionServicePanel), findsNothing);
    });

    testWidgets('an older Quark that names none shows nothing', (tester) async {
      await pumpWithStatus(tester, custom()..remove('mode'));
      expect(find.byType(ConnectionServicePanel), findsNothing);
    });

    testWidgets('a scanned code fills the dialog in and changes nothing', (
      tester,
    ) async {
      await pumpWithStatus(
        tester,
        custom(),
        connectionService: 'https://new.example.org',
      );
      expect(find.byType(ConnectionServiceDialog), findsOneWidget);
      expect(find.text('https://new.example.org'), findsOneWidget);
      expect(changes, isEmpty);
    });
  });
}
