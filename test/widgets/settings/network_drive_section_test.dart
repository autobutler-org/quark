import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/device_app_setup_config.dart';
import 'package:quark/controllers/network_drive_controller.dart';
import 'package:quark/controllers/opds_setup_controller.dart';
import 'package:quark/models/network_drive_models.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/widgets/settings/network_drive_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _addresses = [
  NetworkDriveAddress(
    kind: 'local',
    label: 'Home Wi-Fi',
    origin: 'https://quark.local',
  ),
  NetworkDriveAddress(
    kind: 'remote',
    label: 'Remote access',
    origin: 'https://quark.example.net',
  ),
];

NetworkDriveInfo _info({required bool enabled}) => NetworkDriveInfo(
  enabled: enabled,
  username: 'alice',
  filesPath: '/dav/files/',
  addresses: _addresses,
  driveSerials: const ['ABC123'],
);

const _setupInfo = OpdsSetupInfo(
  catalogPath: '/dav/files/',
  scope: 'dav:read-write',
  username: 'alice',
  addresses: [
    OpdsCatalogAddress(
      kind: 'local',
      label: 'Home Wi-Fi',
      url: 'https://quark.local/dav/files/',
    ),
  ],
  guides: [],
  tlsNote: '',
);

/// A passwords controller over an in-memory list, recording each scope a
/// password was created with.
OpdsSetupController _devices(
  List<OpdsDevicePassword> devices,
  List<String> scopes,
) => OpdsSetupController(
  config: DeviceAppSetupConfig.networkDrive,
  list: () async => List.of(devices),
  getInfo: () async => _setupInfo,
  create: ({required label, required password, required scope}) async {
    scopes.add(scope);
    final device = OpdsDevicePassword(
      id: devices.length + 1,
      label: label,
      scope: scope,
      prefix: 'K7M9',
      createdAt: DateTime.now().toUtc(),
    );
    devices.add(device);
    return OpdsCreatedDevicePassword(
      device: device,
      password: 'K7M9-P2XQ-4VN8-R3WT-6BHY',
    );
  },
  revoke: (id) async => devices.removeWhere((d) => d.id == id),
);

Future<void> _pump(
  WidgetTester tester, {
  required bool isAdmin,
  required NetworkDriveController controller,
  required OpdsSetupController devices,
}) async {
  tester.view.physicalSize = const Size(480, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(controller.dispose);
  addTearDown(devices.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: QuarkTheme.from(
        QuarkThemeColor.classic.tokensFor(Brightness.dark),
        Brightness.dark,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: NetworkDriveSection(
            isAdmin: isAdmin,
            controller: controller,
            devices: devices,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an admin turns the drive on and the rest appears', (
    tester,
  ) async {
    final asked = <bool>[];
    await _pump(
      tester,
      isAdmin: true,
      controller: NetworkDriveController(
        getInfo: () async => _info(enabled: false),
        setEnabled: (enabled) async {
          asked.add(enabled);
          return enabled;
        },
      ),
      devices: _devices([], []),
    );

    expect(find.byKey(const ValueKey('network_drive_card')), findsNothing);
    expect(find.byKey(const ValueKey('webdav_mount_guide_card')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('network_drive_switch')));
    await tester.pumpAndSettle();

    expect(asked, [true]);
    expect(find.byKey(const ValueKey('network_drive_card')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('webdav_mount_guide_card')),
      findsOneWidget,
    );
  });

  testWidgets('a member sees the state and no switch', (tester) async {
    await _pump(
      tester,
      isAdmin: false,
      controller: NetworkDriveController(
        getInfo: () async => _info(enabled: false),
        setEnabled: (_) async => throw UnimplementedError(),
      ),
      devices: _devices([], []),
    );

    expect(find.byKey(const ValueKey('network_drive_switch')), findsNothing);
    expect(find.text('Turned off'), findsOneWidget);
    expect(find.byKey(const ValueKey('network_drive_card')), findsNothing);
  });

  testWidgets('a member creates a view-only password, sees it once, and '
      'removes it', (tester) async {
    final scopes = <String>[];
    await _pump(
      tester,
      isAdmin: false,
      controller: NetworkDriveController(
        getInfo: () async => _info(enabled: true),
        setEnabled: (_) async => throw UnimplementedError(),
      ),
      devices: _devices([], scopes),
    );

    expect(find.text('Turned on'), findsOneWidget);
    // The steps are on the guide below, so the card offers no instructions.
    expect(
      find.byKey(const ValueKey('network_drive_show_guides')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('network_drive_add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('network_drive_label_field')),
      'Work laptop',
    );
    await tester.enterText(
      find.byKey(const ValueKey('network_drive_password_field')),
      'quark-password',
    );
    await tester.tap(
      find.byKey(const ValueKey('network_drive_access_dav:read')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('network_drive_create_submit')));
    await tester.pumpAndSettle();

    expect(scopes, ['dav:read']);
    expect(find.text('K7M9-P2XQ-4VN8-R3WT-6BHY'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('network_drive_copy_password')),
      findsOneWidget,
    );
    expect(find.text('https://quark.local/dav/files/'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('network_drive_reveal_done')));
    await tester.pumpAndSettle();

    expect(find.text('K7M9-P2XQ-4VN8-R3WT-6BHY'), findsNothing);
    expect(find.textContaining('View only · K7M9••••'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('network_drive_remove_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();

    expect(find.text('Work laptop'), findsNothing);
    expect(find.textContaining('No device passwords yet'), findsOneWidget);
  });

  testWidgets('the next password starts as view and change again', (
    tester,
  ) async {
    final scopes = <String>[];
    final devices = _devices([], scopes);
    await _pump(
      tester,
      isAdmin: false,
      controller: NetworkDriveController(
        getInfo: () async => _info(enabled: true),
        setEnabled: (_) async => throw UnimplementedError(),
      ),
      devices: devices,
    );

    await tester.tap(find.byKey(const ValueKey('network_drive_add')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('network_drive_access_dav:read')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('network_drive_create_cancel')));
    await tester.pumpAndSettle();

    expect(devices.access, 'dav:read-write');
  });

  testWidgets('the guide shows the real addresses and USB drives, and '
      'follows the server picked', (tester) async {
    await _pump(
      tester,
      isAdmin: false,
      controller: NetworkDriveController(
        getInfo: () async => _info(enabled: true),
        setEnabled: (_) async => throw UnimplementedError(),
      ),
      devices: _devices([], []),
    );

    expect(find.text('https://quark.local/dav/files/'), findsOneWidget);
    expect(
      find.text('https://quark.local/dav/files/users/alice/'),
      findsOneWidget,
    );
    expect(find.text('https://quark.local/dav/drives/ABC123/'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('webdav_server_1')));
    await tester.pumpAndSettle();

    expect(find.text('https://quark.example.net/dav/files/'), findsOneWidget);
    expect(
      find.text('https://quark.example.net/dav/drives/ABC123/'),
      findsOneWidget,
    );
    expect(find.text('https://quark.local/dav/files/'), findsNothing);
  });

  testWidgets('a failed load shows a sentence and a retry', (tester) async {
    var fail = true;
    await _pump(
      tester,
      isAdmin: true,
      controller: NetworkDriveController(
        getInfo: () async =>
            fail ? throw Exception('boom') : _info(enabled: false),
        setEnabled: (_) async => true,
      ),
      devices: _devices([], []),
    );

    expect(find.byKey(const ValueKey('network_drive_switch')), findsNothing);
    expect(find.textContaining('boom'), findsNothing);

    fail = false;
    await tester.tap(find.byKey(const ValueKey('network_drive_switch_retry')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('network_drive_switch')), findsOneWidget);
  });
}
