import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/file_browser/files_welcome_card.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';

/// [FilesWelcomeCard] offers Open Vault only when [AppId.vault] is granted and
/// [onOpenVault] is provided (#4119).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.welcomeNewOwner();
  });

  tearDown(() async {
    await AppSettings.instance.dismissFilesWelcome();
    AppSettings.instance.clearApps();
  });

  Future<void> pumpCard(
    WidgetTester tester, {
    required VoidCallback? onOpenVault,
    VoidCallback? onConnectPhone,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
      home: Scaffold(
        body: FilesWelcomeCard(
          onUpload: ({chooseDevice = false}) {},
          onCreateFolder: ({chooseDevice = false}) {},
          onOpenVault: onOpenVault,
          onConnectPhone: onConnectPhone,
        ),
      ),
    ),
  );

  final openVault = find.byKey(const ValueKey('welcome_vault'));
  final upload = find.byKey(const ValueKey('welcome_upload'));
  final newFolder = find.byKey(const ValueKey('welcome_new_folder'));

  testWidgets('shows Open Vault when vault is granted and invokes callback', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files, AppId.vault]);
    var tapped = 0;

    await pumpCard(tester, onOpenVault: () => tapped++);

    expect(upload, findsOneWidget);
    expect(newFolder, findsOneWidget);
    expect(openVault, findsOneWidget);

    await tester.tap(openVault);
    await tester.pump();
    expect(tapped, 1);
  });

  testWidgets(
    'hides Open Vault without vault grant while keeping Files actions',
    (tester) async {
      AppSettings.instance.setApps([AppId.files]);

      await pumpCard(tester, onOpenVault: () {});

      expect(upload, findsOneWidget);
      expect(newFolder, findsOneWidget);
      expect(openVault, findsNothing);
    },
  );

  testWidgets('reacts live when vault grant is revoked or granted', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files, AppId.vault]);

    await pumpCard(tester, onOpenVault: () {});
    expect(openVault, findsOneWidget);

    AppSettings.instance.setApps([AppId.files]);
    await tester.pump();
    expect(openVault, findsNothing);

    AppSettings.instance.setApps([AppId.files, AppId.vault]);
    await tester.pump();
    expect(openVault, findsOneWidget);
  });

  // #2345: a new owner who set the Quark up in a browser is offered to
  // connect their phone next, and only when the page gives the action.
  testWidgets('offers Connect a phone only when given', (tester) async {
    final connect = find.byKey(const ValueKey('welcome_connect_phone'));
    var tapped = 0;

    await pumpCard(tester, onOpenVault: null);
    expect(connect, findsNothing);

    await pumpCard(tester, onOpenVault: null, onConnectPhone: () => tapped++);
    await tester.tap(connect);
    await tester.pump();
    expect(tapped, 1);
  });
}
