import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/phone_free_up_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/router.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark/widgets/settings/phone_backup_section.dart';
import 'package:quark/widgets/settings/phone_free_up_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// The Phone backup section of Settings (#4162), over a controller whose
/// phone and Quark are fakes.
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);
  const builtIn = UploadTarget(
    serial: '',
    name: 'Built-in storage',
    mountPoint: '/',
    isInternal: true,
  );

  final enabled = find.byKey(const ValueKey('settings_phone_backup_enabled'));
  final device = find.byKey(const ValueKey('settings_phone_backup_device'));
  final name = find.byKey(const ValueKey('settings_phone_backup_name'));
  final wifiOnly = find.byKey(
    const ValueKey('settings_phone_backup_wifi_only'),
  );
  final chargingOnly = find.byKey(
    const ValueKey('settings_phone_backup_charging_only'),
  );
  final freeUp = find.byKey(const ValueKey('settings_phone_backup_free_up'));
  final changeAccess = find.byKey(
    const ValueKey('settings_phone_backup_change_access'),
  );

  final useMobileData = find.byKey(
    const ValueKey('phone_backup_mobile_data_confirm'),
  );
  final keepWifiOnly = find.byKey(
    const ValueKey('phone_backup_mobile_data_cancel'),
  );

  Future<void> tapEnabled(WidgetTester tester) async {
    await tester.tap(
      find.descendant(of: enabled, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> turnOn(WidgetTester tester) async {
    await tapEnabled(tester);
    if (keepWifiOnly.evaluate().isEmpty) return;
    await tester.tap(keepWifiOnly);
    await tester.pumpAndSettle();
  }

  late PhoneBackupSettings settings;
  late PhoneBackupAccess access;
  late int pickerOpened;
  late bool devicesFail;
  late _Background background;
  late SharedLibrary library;

  setUp(() {
    background = _Background();
    settings = const PhoneBackupSettings();
    access = PhoneBackupAccess.full;
    pickerOpened = 0;
    devicesFail = false;
    library = const SharedLibrary.off();
  });

  /// Pumps [PhoneBackupSection] at [size] and verifies no exceptions occur.
  Future<void> pumpSection(
    WidgetTester tester, {
    Size size = wideViewport,
    void Function()? given,
  }) async {
    setViewport(tester, size);
    given?.call();
    final controller = PhoneBackupController(
      access: ({bool request = false}) async => access,
      chooseAllowedPhotos: () async => pickerOpened++,
      listAssets: () async => const [],
      isOnWifi: () async => true,
      deviceModel: () async => 'Pixel 8',
      listDevices: () async => const [],
      resolveSerial: ({required pick, bool chooseDevice = false}) async {
        if (devicesFail) throw Exception('no devices');
        return (await pick(const [builtIn], builtIn, null))?.serial;
      },
      knownHashes: (_) async => const {},
      openLedger: (_) async => InMemoryPhoneBackupLedger(),
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      saveSettings: (_, saved) async => settings = saved,
      getSharedLibrary: () async => library,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isAdmin: () => true,
      isSupported: () => true,
      background: background,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneBackupSection(
              controller: controller,
              pickDevice: (_, initial, _) async => initial,
              freeUpDialog: () => PhoneFreeUpDialog(
                controller: PhoneFreeUpController(
                  listAssets: () async => const [],
                  openLedger: (_) async => InMemoryPhoneBackupLedger(),
                  knownHashes: (_) async => const {},
                  deleteAssets: (_) async => const PhoneFreeUpDeleted([]),
                  account: () => (key: 'quark-ada', home: '/users/ada'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Runs [body] against both viewports for layout smoke coverage.
  void testBothViewports(
    String description,
    Future<void> Function(WidgetTester tester) body,
  ) {
    for (final size in [narrowViewport, wideViewport]) {
      final label = size == narrowViewport ? 'narrow' : 'wide';
      testWidgets('$description ($label)', (tester) async {
        await pumpSection(tester, size: size);
        await body(tester);
        expect(tester.takeException(), isNull);
      });
    }
  }

  bool isOn(WidgetTester tester, Finder row) =>
      tester.widget<SettingsRow>(row).value!;

  testWidgets('shows only the switch while backup is off', (tester) async {
    await pumpSection(tester);
    expect(find.text(PhoneBackupText.title), findsOneWidget);
    expect(isOn(tester, enabled), isFalse);
    expect(device, findsNothing);
    expect(name, findsNothing);
    expect(wifiOnly, findsNothing);
    expect(chargingOnly, findsNothing);
  });

  final toShared = find.byKey(
    const ValueKey('settings_phone_backup_shared_library'),
  );

  testWidgets(
    'offers the shared library while there is one, off at first (#4181)',
    (tester) async {
      await pumpSection(
        tester,
        given: () {
          settings = const PhoneBackupSettings(enabled: true, serial: '');
          library = const SharedLibrary(path: 'groups/everyone/Shared library');
        },
      );
      expect(isOn(tester, toShared), isFalse);

      await tester.ensureVisible(toShared);
      await tester.tap(
        find.descendant(of: toShared, matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();

      expect(settings.toSharedLibrary, isTrue);
      expect(isOn(tester, toShared), isTrue);
    },
  );

  testWidgets('offers no shared library while there is none (#4181)', (
    tester,
  ) async {
    await pumpSection(
      tester,
      given: () =>
          settings = const PhoneBackupSettings(enabled: true, serial: ''),
    );
    expect(wifiOnly, findsOneWidget);
    expect(toShared, findsNothing);
  });

  for (final (answer, wifiOnlyAfter, act) in [
    (
      'Use mobile data turns Wi-Fi only off',
      false,
      (WidgetTester tester) => tester.tap(useMobileData),
    ),
    (
      'Wi-Fi only keeps it on',
      true,
      (WidgetTester tester) => tester.tap(keepWifiOnly),
    ),
    (
      'closing the question keeps Wi-Fi only on',
      true,
      (WidgetTester tester) => tester.tapAt(const Offset(4, 4)),
    ),
  ]) {
    testWidgets('turning it on asks about mobile data once: $answer', (
      tester,
    ) async {
      await pumpSection(tester);
      await tapEnabled(tester);
      expect(find.text(PhoneBackupText.mobileDataTitle), findsOneWidget);
      expect(find.text(PhoneBackupText.mobileDataDetail), findsOneWidget);
      expect(settings.enabled, isFalse, reason: 'nothing runs before it');

      await act(tester);
      await tester.pumpAndSettle();
      expect(settings.enabled, isTrue);
      expect(isOn(tester, wifiOnly), wifiOnlyAfter);

      await tapEnabled(tester);
      expect(settings.enabled, isFalse);
      await tapEnabled(tester);
      expect(find.text(PhoneBackupText.mobileDataTitle), findsNothing);
      expect(settings.enabled, isTrue);
      expect(settings.wifiOnly, wifiOnlyAfter);
    });
  }

  testBothViewports('turning it on shows the device, the name and Wi-Fi only', (
    tester,
  ) async {
    await turnOn(tester);

    expect(settings.enabled, isTrue);
    expect(isOn(tester, enabled), isTrue);
    expect(
      find.byKey(const ValueKey('settings_phone_backup_status')),
      findsOneWidget,
      reason: 'the row that opens the Phone backup screen (#4166)',
    );
    expect(
      find.descendant(
        of: device,
        matching: find.text(PhoneBackupText.builtInStorage),
      ),
      findsOneWidget,
    );
    expect(tester.widget<TextField>(name).controller!.text, 'Pixel 8');
    expect(isOn(tester, wifiOnly), isTrue);
    expect(find.text(PhoneBackupText.limitedAccess), findsNothing);
  });

  testWidgets('the free up space row opens its dialog', (tester) async {
    await pumpSection(tester);
    expect(freeUp, findsNothing, reason: 'hidden while backup is off');
    await turnOn(tester);

    await tester.ensureVisible(freeUp);
    await tester.tap(freeUp);
    await tester.pumpAndSettle();

    expect(find.byType(PhoneFreeUpDialog), findsOneWidget);
    expect(find.text(PhoneBackupText.freeUpNothing), findsOneWidget);
  });

  testWidgets('says so when the phone allows only some photos', (tester) async {
    await pumpSection(tester);
    access = PhoneBackupAccess.limited;
    await turnOn(tester);

    expect(find.text(PhoneBackupText.limitedAccess), findsOneWidget);
    await tester.ensureVisible(changeAccess);
    await tester.tap(changeAccess);
    await tester.pumpAndSettle();
    expect(pickerOpened, 1);
  });

  testWidgets('stays off and says why when the phone refuses', (tester) async {
    await pumpSection(tester);
    access = PhoneBackupAccess.denied;
    await turnOn(tester);

    expect(settings.enabled, isFalse);
    expect(find.text(PhoneBackupText.noAccess), findsOneWidget);
    expect(device, findsNothing);
  });

  testWidgets('saves the name and the Wi-Fi switch', (tester) async {
    await pumpSection(tester);
    await turnOn(tester);

    await tester.enterText(name, "Ada's phone");
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(settings.phoneName, "Ada's phone");

    await tester.ensureVisible(wifiOnly);
    await tester.tap(
      find.descendant(of: wifiOnly, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
    expect(settings.wifiOnly, isFalse);
  });

  testWidgets('says so when the storage devices cannot be listed', (
    tester,
  ) async {
    await pumpSection(tester);
    devicesFail = true;
    await turnOn(tester);

    expect(settings.enabled, isFalse);
    expect(find.text("Couldn't load your storage devices."), findsOneWidget);
  });

  testWidgets('offers Only while charging where backup runs closed', (
    tester,
  ) async {
    await pumpSection(tester);
    await turnOn(tester);

    // Tests run as Android.
    expect(find.text(PhoneBackupText.backgroundNoteAndroid), findsOneWidget);
    expect(isOn(tester, chargingOnly), isFalse);
    await tester.ensureVisible(chargingOnly);
    await tester.tap(
      find.descendant(of: chargingOnly, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
    expect(settings.chargingOnly, isTrue);
    expect(background.chargingOnly, isTrue);
  });

  testWidgets('says iPhone decides when it runs on iOS', (tester) async {
    await pumpSection(tester);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await turnOn(tester);

    final iosNote = find.text(PhoneBackupText.backgroundNote);
    final androidNote = find.text(PhoneBackupText.backgroundNoteAndroid);
    debugDefaultTargetPlatformOverride = null;
    expect(iosNote, findsOneWidget);
    expect(androidNote, findsNothing);
  });

  testWidgets('leaves out Only while charging where it never runs closed', (
    tester,
  ) async {
    await pumpSection(tester);
    background.isAvailable = false;
    await turnOn(tester);

    expect(wifiOnly, findsOneWidget);
    expect(chargingOnly, findsNothing);
    expect(find.text(PhoneBackupText.backgroundNote), findsNothing);
    expect(find.text(PhoneBackupText.backgroundNoteAndroid), findsNothing);
  });

  testWidgets('photo permissions link opens /privacy?section=permissions', (
    tester,
  ) async {
    setViewport(tester, narrowViewport);
    String? landed;
    final controller = PhoneBackupController(
      access: ({bool request = false}) async => access,
      chooseAllowedPhotos: () async => pickerOpened++,
      listAssets: () async => const [],
      isOnWifi: () async => true,
      deviceModel: () async => 'Pixel 8',
      listDevices: () async => const [],
      resolveSerial: ({required pick, bool chooseDevice = false}) async =>
          (await pick(const [builtIn], builtIn, null))?.serial,
      knownHashes: (_) async => const {},
      openLedger: (_) async => InMemoryPhoneBackupLedger(),
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      saveSettings: (_, saved) async => settings = saved,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isAdmin: () => true,
      isSupported: () => true,
      background: background,
    );
    addTearDown(controller.dispose);

    final testRouter = GoRouter(
      initialLocation: '/settings/general',
      routes: [
        GoRoute(
          path: '/settings/general',
          builder: (_, _) => Scaffold(
            body: SingleChildScrollView(
              child: PhoneBackupSection(controller: controller),
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.privacy,
          builder: (_, state) {
            landed = state.uri.toString();
            return const Scaffold(body: Text('privacy'));
          },
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        routerConfig: testRouter,
      ),
    );
    await tester.pumpAndSettle();

    final link = find.byKey(const ValueKey('settings_phone_backup_privacy'));
    expect(link, findsOneWidget);
    await tester.tap(link);
    await tester.pumpAndSettle();

    expect(landed, '/privacy?section=permissions');
    expect(find.text('privacy'), findsOneWidget);
  });
}

/// The phone's background work, which only records what it is asked.
class _Background implements PhoneBackupBackground {
  @override
  bool isAvailable = true;

  @override
  bool get canHandOff => false;

  bool? chargingOnly;

  @override
  void listen({
    required Future<bool> Function(PhoneBackupWake wake) onWake,
    required VoidCallback onStop,
  }) {}

  @override
  Future<void> schedule({
    required bool enabled,
    required bool chargingOnly,
    required bool wifiOnly,
  }) async => this.chargingOnly = chargingOnly;

  @override
  Future<void> progress({
    required String title,
    required String text,
    required bool foreground,
  }) async {}

  @override
  Future<void> requestNotifications() async {}

  @override
  Future<bool> handOff({
    required String id,
    required String sessionId,
    required String path,
    required int offset,
    required int total,
    required bool wifiOnly,
    required Map<String, dynamic> tag,
  }) async => false;

  @override
  Future<({Set<String> inFlight, List<PhoneBackupHandOffResult> finished})>
  takeHandOffs() async =>
      (inFlight: <String>{}, finished: const <PhoneBackupHandOffResult>[]);
}
