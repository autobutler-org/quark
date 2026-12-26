import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/widgets/settings/connect_device_section.dart';
import 'package:quark/widgets/settings/hostname_section.dart';
import 'package:quark/widgets/settings/settings_network_tab.dart';
import 'package:quark/widgets/settings/ssh_access_section.dart';

import '../../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #2344: the device name is an admin's to change, so the Network tab asks
/// the Quark about it for an admin only, above SSH access.
void main() {
  setUp(() {
    // A Quark with none of the endpoints: every section that asks gets a 404.
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient(
      (request) async => http.Response(jsonEncode({'error': ''}), 404),
    );
  });
  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  Future<void> pumpTab(
    WidgetTester tester,
    Size size, {
    required bool isAdmin,
    bool hasHost = true,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsNetworkTab(
            hasHost: hasHost,
            isAdmin: isAdmin,
            remoteAccess: const Text('remote access card'),
            connectedDevices: const Text('connected devices card'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('an admin gets device name above SSH access at $size', (
      tester,
    ) async {
      await pumpTab(tester, size, isAdmin: true);

      expect(tester.takeException(), isNull);
      expect(find.byType(HostnameSection), findsOneWidget);
      // This Quark answers 404, so the device name takes no space and SSH
      // access, which carries its own heading (#5458), starts where it does.
      expect(
        tester.getTopLeft(find.byType(HostnameSection)).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(SshAccessSection)).dy),
      );
    });
  }

  testWidgets('a member is not offered the device name', (tester) async {
    await pumpTab(tester, wideViewport, isAdmin: false);

    expect(tester.takeException(), isNull);
    expect(find.byType(HostnameSection), findsNothing);
    expect(find.byType(SshAccessSection), findsNothing);
  });

  // #3217: Connect a device asks the Quark too, and takes no room on one
  // too old to say.
  testWidgets('connect a device sits above remote access', (tester) async {
    await pumpTab(tester, wideViewport, isAdmin: false);

    // A zero-height first item counts as offstage to a finder.
    final section = find.byType(ConnectDeviceSection, skipOffstage: false);
    expect(section, findsOneWidget);
    expect(find.text('Connect a device'), findsNothing);
    expect(tester.getSize(section).height, 0);
    expect(
      tester.getTopLeft(section).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text('Remote access')).dy),
    );
  });

  testWidgets('nobody gets it with no Quark set', (tester) async {
    await pumpTab(tester, wideViewport, isAdmin: true, hasHost: false);

    expect(tester.takeException(), isNull);
    expect(find.byType(HostnameSection), findsNothing);
    expect(
      find.byType(ConnectDeviceSection, skipOffstage: false),
      findsNothing,
    );
  });
}
