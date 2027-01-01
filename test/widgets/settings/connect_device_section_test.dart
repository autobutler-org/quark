// cspell:ignore EFGH IJKL MNOP

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connect_device_controller.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/android_install_urls.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/connect_device_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _info = QuarkConnectInfo(
  homeAddress: 'https://quark.local',
  fingerprint: 'ABCD-EFGH-IJKL-MNOP',
  pairingLink: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
);

Future<void> _pump(
  WidgetTester tester,
  Future<QuarkConnectInfo> Function() answer, {
  Future<bool> Function(Uri url)? openUrl,
}) async {
  final events = StreamController<FileEvent>.broadcast();
  final controller = ConnectDeviceController(
    getConnectInfo: answer,
    events: events.stream,
  );
  addTearDown(() {
    controller.dispose();
    return events.close();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ConnectDeviceSection(
            controller: controller,
            openUrl: openUrl ?? (_) async => true,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// #3217: the section maps the Quark's answer into the package panel.
void main() {
  testWidgets('shows the Quark’s address, code and ID', (tester) async {
    await _pump(tester, () async => _info);

    expect(find.byKey(const ValueKey('connect_device_section')), findsOne);
    expect(find.text('Connect a device'), findsOneWidget);
    final panel = tester.widget<ConnectDevicePanel>(
      find.byType(ConnectDevicePanel),
    );
    expect(
      panel.info,
      const ConnectDeviceInfo(
        address: 'https://quark.local',
        fingerprint: 'ABCD-EFGH-IJKL-MNOP',
        pairingLink: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
        appLink: 'quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP',
      ),
    );
  });

  testWidgets('the code opens the Quark app on a phone (#6091)', (
    tester,
  ) async {
    await _pump(tester, () async => _info);

    final code = tester.widget<QuarkQrCode>(
      find.byKey(const ValueKey('connect_device_qr')),
    );
    expect(
      code.data,
      'quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP',
    );
    // A laptop still gets the web address and link as text.
    expect(find.text('https://quark.local'), findsOneWidget);
    expect(find.text(_info.pairingLink), findsOneWidget);
  });

  testWidgets('Get it here opens the download page', (tester) async {
    final opened = <Uri>[];
    await _pump(
      tester,
      () async => _info,
      openUrl: (url) async {
        opened.add(url);
        return true;
      },
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('connect_device_get_app')),
    );
    await tester.tap(find.byKey(const ValueKey('connect_device_get_app')));
    await tester.pump();
    expect(opened, [Uri.parse(AndroidInstallUrls.githubLatestRelease)]);
  });

  testWidgets('takes no room on a Quark too old to say', (tester) async {
    await _pump(tester, () async => throw const ApiException(404));

    expect(find.byKey(const ValueKey('connect_device_section')), findsNothing);
    expect(tester.getSize(find.byType(ConnectDeviceSection)).height, 0);
  });

  testWidgets('words a failure with Errors', (tester) async {
    await _pump(tester, () async => throw const ApiException(503));

    expect(
      find.text(
        Errors.message(
          const ApiException(503),
          'load how to connect to your Quark',
        ),
      ),
      findsOneWidget,
    );
  });
}
