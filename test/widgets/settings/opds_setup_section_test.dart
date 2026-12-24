// cspell:ignore opds OPDS KOReader Kobo
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
}
