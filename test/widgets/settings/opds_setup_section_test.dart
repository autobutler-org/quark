// cspell:ignore opds OPDS KOReader Kobo Symfonium Amperfy
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/device_app_setup_config.dart';
import 'package:quark/controllers/opds_setup_controller.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/widgets/settings/opds_setup_section.dart';
import 'package:quark/widgets/settings/settings_account_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  testWidgets('creates a reading app password, reveals setup, and revokes it', (
    tester,
  ) async {
    var devices = <OpdsDevicePassword>[];
    final createdDevice = OpdsDevicePassword(
      id: 11,
      label: 'Kindle Paperwhite',
      scope: 'books:opds',
      prefix: 'K7M9',
      createdAt: DateTime.now().toUtc(),
    );
    final controller = OpdsSetupController(
      list: () async => devices,
      getInfo: () async => const OpdsSetupInfo(
        catalogPath: '/opds',
        scope: 'books:opds',
        username: 'alice',
        addresses: [
          OpdsCatalogAddress(
            kind: 'local',
            label: 'Home Wi-Fi',
            url: 'https://quark.local/opds',
          ),
        ],
        guides: [
          OpdsSetupGuide(client: 'KOReader', steps: 'Open OPDS catalog.'),
          OpdsSetupGuide(client: 'Moon+ Reader', steps: 'Open Net Library.'),
          OpdsSetupGuide(client: 'Kobo', steps: 'Install KOReader on Kobo.'),
        ],
        tlsNote: 'Home cert note.',
      ),
      create: ({required label, required password}) async {
        devices = [createdDevice];
        return OpdsCreatedDevicePassword(
          device: createdDevice,
          password: 'K7M9-P2XQ-4VN8-R3WT-6BHY',
        );
      },
      revoke: (id) async {
        devices = devices.where((d) => d.id != id).toList();
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: OpdsSetupSection(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('No reading apps connected yet'),
      findsOneWidget,
    );

    // Open Add reading app dialog and submit.
    await tester.tap(find.byKey(const ValueKey('opds_setup_add')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('opds_setup_label_field')),
      'Kindle Paperwhite',
    );
    await tester.enterText(
      find.byKey(const ValueKey('opds_setup_password_field')),
      'quark-password',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('opds_setup_create_submit')));
    await tester.pumpAndSettle();

    // One-time reveal dialog appears with password and setup guides.
    expect(find.text('Reading app ready'), findsOneWidget);
    expect(find.text('K7M9-P2XQ-4VN8-R3WT-6BHY'), findsOneWidget);
    expect(find.text('KOReader'), findsOneWidget);
    expect(find.text('Moon+ Reader'), findsOneWidget);
    expect(find.text('Kobo'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('opds_setup_reveal_done')));
    await tester.pumpAndSettle();

    // Created device appears in the section list.
    expect(find.byKey(const ValueKey('opds_setup_device_11')), findsOneWidget);

    // Revoke the device after confirmation.
    await tester.tap(find.byKey(const ValueKey('opds_setup_remove_11')));
    await tester.pumpAndSettle();
    expect(find.text('Remove Kindle Paperwhite?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('opds_setup_revoke_confirm')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('opds_setup_device_11')), findsNothing);
    expect(
      find.textContaining('No reading apps connected yet'),
      findsOneWidget,
    );
  });

  testWidgets('SettingsAccountTab shows readingApps slot only when provided', (
    tester,
  ) async {
    Future<void> pumpTab(Widget? readingApps) => tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        home: Scaffold(
          body: SettingsAccountTab(
            signedIn: true,
            isAdmin: false,
            readingApps: readingApps,
            onSignOut: () {},
            onChangePassword: () {},
            onNewRecoveryPhrase: () {},
            onOpenAccountAndData: () {},
            onOpenUsers: () {},
          ),
        ),
      ),
    );

    await pumpTab(null);
    expect(find.byKey(const ValueKey('opds_setup_slot_marker')), findsNothing);

    await pumpTab(const SizedBox(key: ValueKey('opds_setup_slot_marker')));
    expect(
      find.byKey(const ValueKey('opds_setup_slot_marker')),
      findsOneWidget,
    );
  });

  testWidgets('creates a music app password, reveals setup, and revokes it', (
    tester,
  ) async {
    var devices = <OpdsDevicePassword>[];
    final createdDevice = OpdsDevicePassword(
      id: 21,
      label: 'My phone',
      scope: 'music:subsonic',
      prefix: 'K7M9',
      createdAt: DateTime.now().toUtc(),
    );
    final controller = OpdsSetupController(
      config: DeviceAppSetupConfig.musicApps,
      list: () async => devices,
      getInfo: () async => const OpdsSetupInfo(
        catalogPath: '/rest',
        scope: 'music:subsonic',
        username: 'alice',
        addresses: [
          OpdsCatalogAddress(
            kind: 'local',
            label: 'Home Wi-Fi',
            url: 'https://quark.local',
          ),
        ],
        guides: [
          OpdsSetupGuide(client: 'Symfonium (Android)', steps: 'Add Quark.'),
          OpdsSetupGuide(client: 'Amperfy', steps: 'Choose Subsonic.'),
        ],
        tlsNote: 'Home cert note.',
      ),
      create: ({required label, required password}) async {
        devices = [createdDevice];
        return OpdsCreatedDevicePassword(
          device: createdDevice,
          password: 'K7M9-P2XQ-4VN8-R3WT-6BHY',
        );
      },
      revoke: (id) async {
        devices = devices.where((d) => d.id != id).toList();
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: OpdsSetupSection(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Music player apps'), findsOneWidget);
    expect(find.textContaining('No music apps connected yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('opds_setup_add')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('music_apps_add')));
    await tester.pumpAndSettle();
    expect(find.textContaining('only opens your music'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('music_apps_label_field')),
      'My phone',
    );
    await tester.enterText(
      find.byKey(const ValueKey('music_apps_password_field')),
      'quark-password',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('music_apps_create_submit')));
    await tester.pumpAndSettle();

    expect(find.text('Music app ready'), findsOneWidget);
    expect(find.text('K7M9-P2XQ-4VN8-R3WT-6BHY'), findsOneWidget);
    expect(find.text('Server address'), findsOneWidget);
    expect(find.text('https://quark.local'), findsOneWidget);
    expect(find.text('Symfonium (Android)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_apps_reveal_done')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music_apps_device_21')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_apps_remove_21')));
    await tester.pumpAndSettle();
    expect(find.text('Remove My phone?'), findsOneWidget);
    expect(find.textContaining("won't be able to play music"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music_apps_revoke_confirm')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music_apps_device_21')), findsNothing);
  });

  testWidgets('SettingsAccountTab shows musicApps under readingApps', (
    tester,
  ) async {
    Future<void> pumpTab({Widget? readingApps, Widget? musicApps}) =>
        tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.from(
              QuarkThemeColor.classic.tokensFor(Brightness.dark),
              Brightness.dark,
            ),
            home: Scaffold(
              body: SettingsAccountTab(
                signedIn: true,
                isAdmin: false,
                readingApps: readingApps,
                musicApps: musicApps,
                onSignOut: () {},
                onChangePassword: () {},
                onNewRecoveryPhrase: () {},
                onOpenAccountAndData: () {},
                onOpenUsers: () {},
              ),
            ),
          ),
        );

    const reading = ValueKey('reading_slot_marker');
    const music = ValueKey('music_slot_marker');

    await pumpTab();
    expect(find.byKey(music), findsNothing);

    await pumpTab(
      readingApps: const SizedBox(key: reading, height: 10),
      musicApps: const SizedBox(key: music, height: 10),
    );
    expect(find.byKey(music), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(music)).dy,
      greaterThan(tester.getTopLeft(find.byKey(reading)).dy),
    );
  });
}
