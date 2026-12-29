import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/restart_controller.dart';
import 'package:quark/controllers/updates_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/restart_status.dart';
import 'package:quark/models/update_status.dart';
import 'package:quark/pages/updates_page.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// Covers [UpdatesPage]: initial load through AutoRefreshMixin, toggling
/// automatic updates, changing the quiet hour, checking now, postponing an
/// active update, opening release notes, and rendering unavailable devices.
void main() {
  UpdateStatus sampleStatus({
    bool available = true,
    String? reason,
    bool enabled = true,
    int quietHour = 3,
    UpdatePhase state = UpdatePhase.staged,
    String message =
        'Version v0.43.0 is ready and will finish installing when '
        'the device restarts.',
    String installedVersion = '0.42.0',
    String? stagedVersion = '0.43.0',
  }) => UpdateStatus(
    available: available,
    reason: reason,
    enabled: enabled,
    quietHour: quietHour,
    state: state,
    message: message,
    installedVersion: installedVersion,
    stagedVersion: stagedVersion,
    lastCheckedAt: DateTime.utc(2026, 12, 18, 3, 0),
  );

  Future<void> pumpPage(
    WidgetTester tester, {
    required UpdatesController controller,
    Future<bool> Function(Uri uri)? launchExternalUrl,
    Size size = const Size(1280, 1200),
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: UpdatesPage(
          controller: controller,
          launchExternalUrl: launchExternalUrl,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('shows current and available version, schedule, and activity', (
    tester,
  ) async {
    final launched = <Uri>[];
    final controller = UpdatesController(
      getStatus: () async => sampleStatus(),
      listJobs: ({required kinds}) async => [
        Job(
          id: 9,
          kind: JobKinds.autoUpdate,
          name: 'Automatic Quark update',
          status: JobStatus.completed,
          createdAt: DateTime.utc(2026, 12, 18, 3, 0),
          params: const {'trigger': 'scheduled'},
          detail: const {'state': 'staged', 'message': 'Version 0.43.0 ready.'},
        ),
      ],
      events: () => const Stream.empty(),
    );
    addTearDown(controller.dispose);

    await pumpPage(
      tester,
      controller: controller,
      launchExternalUrl: (uri) async {
        launched.add(uri);
        return true;
      },
    );

    expect(find.byKey(const ValueKey('updates_page')), findsOneWidget);
    expect(find.text('Update ready'), findsNWidgets(2));
    expect(find.text('v0.42.0'), findsOneWidget);
    expect(find.text('v0.43.0'), findsOneWidget);
    expect(find.byKey(const ValueKey('updates_auto_switch')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('updates_quiet_hour_picker')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('update_activity_9')), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('updates_release_notes_button')),
    );
    await tester.pump();
    expect(launched.single.toString(), endsWith('/tag/v0.42.0'));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('toggles automatic updates and triggers check and postpone', (
    tester,
  ) async {
    var enabled = true;
    var active = false;
    final canceled = <int>[];

    final controller = UpdatesController(
      getStatus: () async => sampleStatus(
        enabled: enabled,
        state: active ? UpdatePhase.checking : UpdatePhase.upToDate,
        stagedVersion: null,
        message: active ? 'Checking for updates...' : 'Quark is up to date.',
      ),
      updateSettings: ({required enabled, quietHour, timeZone}) async {
        return sampleStatus(
          enabled: enabled,
          quietHour: quietHour ?? 3,
          state: UpdatePhase.upToDate,
          stagedVersion: null,
          message: 'Quark is up to date.',
        );
      },
      triggerCheck: () async {
        active = true;
        return 21;
      },
      listJobs: ({required kinds}) async => active
          ? [
              Job(
                id: 21,
                kind: JobKinds.autoUpdate,
                name: 'Check for Quark updates',
                status: JobStatus.running,
                createdAt: DateTime.utc(2026, 12, 18, 9, 0),
                params: const {'trigger': 'manual'},
              ),
            ]
          : const [],
      cancelJob: (id) async {
        canceled.add(id);
        active = false;
        return Job(
          id: id,
          kind: JobKinds.autoUpdate,
          name: 'Check for Quark updates',
          status: JobStatus.canceled,
          createdAt: DateTime.utc(2026, 12, 18, 9, 0),
        );
      },
      events: () => const Stream.empty(),
    );
    addTearDown(controller.dispose);

    await pumpPage(tester, controller: controller);

    await tester.tap(find.byKey(const ValueKey('updates_auto_switch')));
    await tester.pump();
    expect(controller.enabled, isFalse);

    await tester.tap(find.byKey(const ValueKey('updates_check_now_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('updates_defer_button')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('updates_defer_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(canceled, [21]);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hides schedule controls and activity when unavailable', (
    tester,
  ) async {
    final controller = UpdatesController(
      getStatus: () async => sampleStatus(
        available: false,
        reason: 'ota_not_configured',
        enabled: false,
        state: UpdatePhase.unavailable,
        stagedVersion: null,
        message: "Automatic updates aren't available on this device.",
      ),
      listJobs: ({required kinds}) async => const [],
      events: () => const Stream.empty(),
    );
    addTearDown(controller.dispose);

    await pumpPage(tester, controller: controller, size: const Size(360, 640));

    expect(
      find.byKey(const ValueKey('updates_unavailable_notice')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('updates_auto_switch')), findsNothing);
    expect(find.byKey(const ValueKey('updates_activity_list')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('restarts the device only after the admin confirms', (
    tester,
  ) async {
    var restarts = 0;
    Future<UpdateStatus> getStatus() async => restarts == 0
        ? sampleStatus()
        : sampleStatus(
            state: UpdatePhase.upToDate,
            message: 'Quark is up to date.',
            installedVersion: '0.43.0',
            stagedVersion: null,
          );
    final controller = UpdatesController(
      getStatus: getStatus,
      restart: RestartController(
        getStatus: () async =>
            const RestartStatus(available: true, restartsDevice: true),
        getUpdateStatus: getStatus,
        restart: () async => restarts++,
        devicePollInterval: const Duration(milliseconds: 10),
      ),
      listJobs: ({required kinds}) async => const [],
      events: () => const Stream.empty(),
    );
    addTearDown(controller.dispose);
    await pumpPage(tester, controller: controller, size: const Size(360, 640));

    final restart = find.byKey(const ValueKey('updates_restart_device_button'));
    await tester.ensureVisible(restart);
    await tester.tap(restart);
    await tester.pumpAndSettle();
    expect(find.text('Restart?'), findsOneWidget);
    expect(find.textContaining('will finish installing.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('restart_cancel')));
    await tester.pumpAndSettle();
    expect(restarts, 0);

    await tester.tap(restart);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('restart_confirm')));
    await tester.pumpAndSettle();
    expect(restarts, 1);
    expect(find.text('v0.43.0'), findsOneWidget);
    expect(restart, findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });
}
