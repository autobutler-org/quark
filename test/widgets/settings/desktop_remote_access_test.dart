import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/widgets/layout/app_bar_trailing_host.dart';
import 'package:quark/widgets/layout/account_sheet/app_account_button.dart';
import 'package:quark/widgets/layout/connection_sheet_button.dart';
import 'package:quark/widgets/layout/remote_access_pause_banner.dart';
import 'package:quark/widgets/settings/settings_device_tab.dart';
import 'package:quark/widgets/settings/this_phone_card.dart';
import 'package:quark/widgets/settings/this_phone_diagnostics_card.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// #3779, #4097 and #5677: macOS (and web) has no on-device node, so Settings'
/// This device section and the connection sheet hide the device's
/// remote-access switch and pause banner and say why, once. Linux and Windows
/// run their own node and show "this computer" wording, pause/resume, and diagnostics.
void main() {
  setUpAll(() async {
    mockSecureStorage();
    // The General tab's host manager reads the saved hosts.
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });

  setUp(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient(
      (request) async =>
          http.Response(jsonEncode({'enabled': true, 'connected': true}), 200),
    );
  });
  tearDown(resetSharedHttpClient);

  test('names the section for the device', () {
    expect(
      remoteAccessOnThisDevice(TargetPlatform.android),
      remoteAccessOnThisPhone,
    );
    for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
      expect(remoteAccessOnThisDevice(platform), remoteAccessOnThisComputer);
    }
  });

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('hides phone remote access at ${size.width}x${size.height}', (
      tester,
    ) async {
      expect(kIsWeb, isFalse);
      setViewport(tester, size);

      final hostChanges = ChangeNotifier();
      addTearDown(hostChanges.dispose);
      final connection = ConnectionController(
        activeHostChanges: hostChanges,
        activeHost: () => HostEntry(
          name: 'Home',
          hostAddress: 'https://quark.local',
          remoteAddress: 'http://100.64.0.7:80',
        ),
        probe: (_) async => false,
        embeddedProxy: (_, {String host = ''}) async => null,
        hasOnDeviceNode: false,
        warmEmbeddedTunnel: (_, {String host = ''}) async {},
        watchEmbeddedTunnel: (_) {},
        readPause: (_) async => null,
        savePause: (_, _) async {},
        clearPause: (_) async {},
        readPairing: (_) async => null,
        savePairing: (_, _) async {},
        clearPairing: (_) async {},
      );
      // A stored pause is what used to draw the banner and the Paused chip
      // for a node this build does not run.
      await connection.pause(DevicePauseChoice.untilManual);
      await connection.check();

      final session = ValueNotifier<String?>('token');
      addTearDown(session.dispose);
      final jobs = JobsController(
        listJobs: ({required kinds}) async => const [],
        events: () => const Stream<FileEvent>.empty(),
        session: () => session,
      );
      final notifications = NotificationsController(
        listNotifications: () async => const NotificationList([]),
        readDisabled: () async => {},
        saveEnabled: (_, _) async => {},
        events: () => const Stream<FileEvent>.empty(),
        session: () => session,
      );
      addTearDown(jobs.dispose);
      addTearDown(notifications.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          builder: (context, child) => AppBarTrailingHost(
            jobs: jobs,
            connection: connection,
            notifications: notifications,
            onNavigate: (_) {},
            runsOnDeviceNode: false,
            child: child!,
          ),
          home: const QuarkPageScaffold(
            title: 'Settings',
            icon: QuarkIcons.settings_outlined,
            body: SettingsDeviceTab(
              refreshIntervalSeconds: 15,
              onRefreshIntervalChanged: _ignore,
              demoMode: false,
              onDemoModeChanged: _ignore,
              onHostsChanged: _nothing,
              runsOnDeviceNode: false,
              // What the page passes on every build with a Quark set.
              thisPhone: ThisPhoneCard(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(SettingsDeviceTab), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings_this_device')),
        300,
        scrollable: find
            .descendant(
              of: find.byType(SettingsDeviceTab),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      // A phone's bar folds the connection pill into the account button,
      // whose sheet shows the same panel (#4150).
      final phone = size.width < QuarkAppBar.compactBreakpoint;
      expect(
        find.byType(phone ? AppAccountButton : ConnectionSheetButton),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('remote_access_on_this_phone')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote_access_pause_banner')),
        findsNothing,
      );
      expect(find.text('Paused'), findsNothing);
      expect(find.text('This phone'), findsNothing);
      expect(find.text(desktopRemoteAccessUnavailable), findsOneWidget);

      await tester.tap(
        find.byKey(ValueKey(phone ? 'account_button' : 'connection_indicator')),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('remote_access_on_this_phone')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote_access_pause_banner')),
        findsNothing,
      );
      expect(find.text(desktopRemoteAccessUnavailable), findsOneWidget);
      // check() arms the next look. Dispose before the test ends so that
      // timer is not still pending.
      connection.dispose();
    });
  }

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    group('${platform.name} desktop with an on-device node (#4097, #5677)', () {
      for (final size in [const Size(360, 640), const Size(1280, 800)]) {
        testWidgets('shows "this computer" switch, banner, and diagnostics at '
            '${size.width}x${size.height}', (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          setViewport(tester, size);

          final hostChanges = ChangeNotifier();
          addTearDown(hostChanges.dispose);
          final connection = ConnectionController(
            activeHostChanges: hostChanges,
            activeHost: () => HostEntry(
              name: 'Home',
              hostAddress: 'https://quark.local',
              remoteAddress: 'http://100.64.0.7:80',
            ),
            probe: (_) async => false,
            embeddedProxy: (_, {String host = ''}) async => null,
            hasOnDeviceNode: true,
            warmEmbeddedTunnel: (_, {String host = ''}) async {},
            watchEmbeddedTunnel: (_) {},
            readPause: (_) async => null,
            savePause: (_, _) async {},
            clearPause: (_) async {},
            readPairing: (_) async => null,
            savePairing: (_, _) async {},
            clearPairing: (_) async {},
            nodeStatus: () async =>
                const TunnelStatus(state: TunnelState.stopped),
          );
          await connection.pause(DevicePauseChoice.untilManual);
          await connection.check();

          final session = ValueNotifier<String?>('token');
          addTearDown(session.dispose);
          final jobs = JobsController(
            listJobs: ({required kinds}) async => const [],
            events: () => const Stream<FileEvent>.empty(),
            session: () => session,
          );
          final notifications = NotificationsController(
            listNotifications: () async => const NotificationList([]),
            readDisabled: () async => {},
            saveEnabled: (_, _) async => {},
            events: () => const Stream<FileEvent>.empty(),
            session: () => session,
          );
          addTearDown(jobs.dispose);
          addTearDown(notifications.dispose);

          await tester.pumpWidget(
            MaterialApp(
              theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
              builder: (context, child) => AppBarTrailingHost(
                jobs: jobs,
                connection: connection,
                notifications: notifications,
                onNavigate: (_) {},
                runsOnDeviceNode: true,
                child: child!,
              ),
              home: QuarkPageScaffold(
                title: 'Settings',
                icon: QuarkIcons.settings_outlined,
                body: SettingsDeviceTab(
                  refreshIntervalSeconds: 15,
                  onRefreshIntervalChanged: _ignore,
                  demoMode: false,
                  onDemoModeChanged: _ignore,
                  onHostsChanged: _nothing,
                  runsOnDeviceNode: true,
                  thisPhone: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ThisPhoneCard(connection: connection),
                      ThisPhoneDiagnosticsCard(
                        appVersion: '1.0.0',
                        connection: connection,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text(desktopRemoteAccessUnavailable), findsNothing);
          expect(find.text(remoteAccessOnThisPhone), findsNothing);
          expect(
            find.byKey(const ValueKey('remote_access_pause_banner')),
            findsOneWidget,
          );

          final deviceScrollable = find
              .descendant(
                of: find.byType(SettingsDeviceTab),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('settings_this_device')),
            300,
            scrollable: deviceScrollable,
          );
          expect(
            find.byKey(const ValueKey('remote_access_on_this_phone')),
            findsOneWidget,
          );
          expect(find.text(remoteAccessOnThisComputer), findsOneWidget);

          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('this_phone_remote_access_details')),
            300,
            scrollable: deviceScrollable,
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('this_phone_remote_access_details')),
          );
          await tester.pumpAndSettle();
          final nodeDiagnostic = find.byKey(
            const ValueKey('remote_access_diagnostic_node'),
          );
          await tester.scrollUntilVisible(
            nodeDiagnostic,
            200,
            scrollable: deviceScrollable,
          );
          expect(find.text('Set up on this computer'), findsOneWidget);
          expect(
            find.descendant(
              of: nodeDiagnostic,
              matching: find.text('Remote access on this computer'),
            ),
            findsOneWidget,
          );
          expect(find.text(remoteAccessOnThisComputer), findsNWidgets(2));

          final phone = size.width < QuarkAppBar.compactBreakpoint;
          await tester.tap(
            find.byKey(
              ValueKey(phone ? 'account_button' : 'connection_indicator'),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text(remoteAccessOnThisComputer), findsNWidgets(3));
          expect(find.text(desktopRemoteAccessUnavailable), findsNothing);

          connection.dispose();
          debugDefaultTargetPlatformOverride = null;
        });
      }
    });
  }

  // #5660: a desktop reaches such a Quark over its own network, node or not.
  testWidgets('keeps the switch for a Quark on the household\'s own network', (
    tester,
  ) async {
    await AppSettings.instance.addHost(
      HostEntry(
        name: 'Home',
        hostAddress: 'https://quark.local',
        ownTailnet: true,
      ),
    );
    setViewport(tester, const Size(1280, 2400));
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SettingsDeviceTab(
            refreshIntervalSeconds: 15,
            onRefreshIntervalChanged: _ignore,
            demoMode: false,
            onDemoModeChanged: _ignore,
            onHostsChanged: _nothing,
            runsOnDeviceNode: false,
            thisPhone: Text('the switch'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('the switch'), findsOneWidget);
    expect(find.text(desktopRemoteAccessUnavailable), findsNothing);
  });
}

void _ignore(Object? _) {}

void _nothing() {}
