import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/feature_flags_controller.dart';
import 'package:quark/models/bluetooth_status.dart';
import 'package:quark/models/feature_flag.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/system/maintenance_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/unreachable_quark.dart';

/// System's Maintenance tab (#4152), which took in Settings' Updates and
/// Features tabs: the installed version, then the beta switches (#2542)
/// above the reset.
void main() {
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  late HttpOverrides? priorOverrides;

  const notes = FeatureFlag(
    key: 'notes',
    label: 'Notes',
    description: 'Hides Notes; stored notes are kept.',
    enabled: true,
  );

  Future<void> reset() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.setSessionToken(null);
    settings.isAdmin.value = false;
    settings.featureFlags.value = const [];
  }

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await reset();
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-session');
    settings.isAdmin.value = true;
    settings.featureFlags.value = const [notes];
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    await reset();
  });

  /// Pumps the tab, tall enough that its whole list is built, far enough
  /// for every load to answer or fail.
  Future<void> pumpTab(
    WidgetTester tester, {
    FeatureFlagsController? featureFlags,
    bool multiInstance = false,
    Future<BluetoothStatus> Function()? getBluetoothStatus,
  }) async {
    setViewport(tester, const Size(1280, 2400));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: MaintenanceTab(
            featureFlags: featureFlags,
            getInstalledVersion: () async => {
              'semver': '0.42.0',
              'gitCommit': 'abcdef123456',
              'multiInstance': multiInstance,
              'updatesDisabled': multiInstance,
            },
            getBluetoothStatus:
                getBluetoothStatus ??
                () async => const BluetoothStatus(available: false),
          ),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('shows the installed version and the NixOS note', (tester) async {
    await pumpTab(tester);

    expect(find.text('0.42.0'), findsOneWidget);
    expect(find.text("What's in this release"), findsOneWidget);
    expect(find.byKey(const ValueKey('updates_managed_note')), findsOneWidget);
    expect(
      find.text('OS and Quark updates are managed by NixOS.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('maintenance_open_updates')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hides Display speaker when the Quark has no Bluetooth', (
    tester,
  ) async {
    await pumpTab(tester);

    expect(
      find.byKey(const ValueKey('maintenance_open_display_speaker')),
      findsNothing,
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hides Display speaker when Bluetooth status fails', (
    tester,
  ) async {
    await pumpTab(
      tester,
      getBluetoothStatus: () async => throw ApiException(403, 'forbidden'),
    );

    expect(
      find.byKey(const ValueKey('maintenance_open_display_speaker')),
      findsNothing,
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shows Display speaker when the Quark has Bluetooth', (
    tester,
  ) async {
    await pumpTab(
      tester,
      getBluetoothStatus: () async => const BluetoothStatus(available: true),
    );

    expect(
      find.byKey(const ValueKey('maintenance_open_display_speaker')),
      findsOneWidget,
    );
    expect(find.text('Display speaker'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('explains container-image updates in multi-instance mode', (
    tester,
  ) async {
    await pumpTab(tester, multiInstance: true);

    expect(find.text('0.42.0'), findsOneWidget);
    expect(find.byKey(const ValueKey('updates_managed_note')), findsOneWidget);
    expect(find.text(Errors.updatesManagedByImage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('lists the betas above the reset', (tester) async {
    await pumpTab(tester);

    final tile = find.byKey(const ValueKey('feature_flag_tile_notes'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings_beta_features')),
        matching: tile,
      ),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('settings_reset_quark'))).dy,
      greaterThan(tester.getTopLeft(tile).dy),
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shows no Beta features while the Quark has none', (
    tester,
  ) async {
    settings.featureFlags.value = const [];
    await pumpTab(tester);

    expect(find.text('Beta features'), findsNothing);
    expect(find.byKey(const ValueKey('settings_reset_quark')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('flipping a flag asks the Quark once, holding the switch', (
    tester,
  ) async {
    final saving = Completer<FeatureFlag>();
    final calls = <(String, bool)>[];
    final controller = FeatureFlagsController(
      setFlag: (key, enabled) {
        calls.add((key, enabled));
        return saving.future;
      },
    );
    addTearDown(controller.dispose);
    await pumpTab(tester, featureFlags: controller);
    final tile = find.byKey(const ValueKey('feature_flag_tile_notes'));

    await tester.tap(tile);
    await tester.pump();
    await tester.tap(tile);
    await tester.pump();
    expect(calls, [('notes', false)]);
    expect(tester.widget<SettingsRow>(tile).onChanged, isNull);

    saving.complete(
      const FeatureFlag(
        key: 'notes',
        label: 'Notes',
        description: 'Hides Notes; stored notes are kept.',
        enabled: false,
      ),
    );
    await tester.pump();
    expect(calls, hasLength(1));
    expect(tester.widget<SettingsRow>(tile).value, isFalse);
    expect(settings.isFeatureEnabled('notes'), isFalse);

    await tester.pumpWidget(const SizedBox());
  });
}
