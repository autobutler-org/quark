// cspell:ignore EFGH IJKL MNOP

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connect_device_controller.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/services/events_service.dart';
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
  Future<QuarkConnectInfo> Function() answer,
) async {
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
          child: ConnectDeviceSection(controller: controller),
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
      ),
    );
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
