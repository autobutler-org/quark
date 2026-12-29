import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/restart_controller.dart';
import 'package:quark/controllers/updates_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/restart_status.dart';
import 'package:quark/models/update_status.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  UpdateStatus makeStatus({
    bool available = true,
    String? reason,
    bool enabled = true,
    int quietHour = 3,
    String? timeZone,
    UpdatePhase state = UpdatePhase.upToDate,
    String message = 'Quark is up to date.',
    String installedVersion = '0.42.0',
    String? stagedVersion,
    bool rolledBack = false,
    DateTime? lastCheckedAt,
    DateTime? nextRetryAt,
    int consecutiveFailures = 0,
    bool busy = false,
  }) => UpdateStatus(
    available: available,
    reason: reason,
    enabled: enabled,
    quietHour: quietHour,
    timeZone: timeZone,
    state: state,
    message: message,
    installedVersion: installedVersion,
    stagedVersion: stagedVersion,
    rolledBack: rolledBack,
    lastCheckedAt: lastCheckedAt,
    nextRetryAt: nextRetryAt,
    consecutiveFailures: consecutiveFailures,
    busy: busy,
  );

  Job makeJob({
    int id = 1,
    JobStatus status = JobStatus.completed,
    String trigger = 'scheduled',
    Map<String, Object?> detail = const {},
  }) => Job(
    id: id,
    kind: JobKinds.autoUpdate,
    name: 'Automatic Quark update',
    status: status,
    createdAt: DateTime.utc(2026, 12, 18, 3, 0),
    params: {'trigger': trigger},
    detail: detail,
  );

  test('loads status and recent auto-update jobs', () async {
    final requestedKinds = <List<String>>[];
    final controller = UpdatesController(
      getStatus: () async => makeStatus(
        state: UpdatePhase.staged,
        stagedVersion: '0.43.0',
        message:
            'Version 0.43.0 is ready and will finish installing when '
            'the device restarts.',
        lastCheckedAt: DateTime.utc(2026, 12, 18, 3, 0),
      ),
      listJobs: ({required kinds}) async {
        requestedKinds.add(kinds);
        return [
          makeJob(
            id: 7,
            status: JobStatus.completed,
            detail: {'state': 'staged', 'message': 'Version 0.43.0 is ready.'},
          ),
        ];
      },
      events: () => const Stream.empty(),
    );
    addTearDown(controller.dispose);

    await controller.load();

    expect(requestedKinds, [
      [JobKinds.autoUpdate],
    ]);
    expect(controller.visualState, QuarkUpdateState.updateReady);
    expect(controller.statusHeadline, 'Update ready');
    expect(controller.installedVersionLabel, 'v0.42.0');
    expect(controller.availableVersionLabel, 'v0.43.0');
    expect(controller.installedReleaseUrl, endsWith('/tag/v0.42.0'));
    expect(controller.availableReleaseUrl, endsWith('/tag/v0.43.0'));
    expect(controller.lastCheckedLabel, isNotNull);
    expect(controller.activityItems, hasLength(1));
    expect(controller.activityItems.single.statusLabel, 'Update ready');
  });

  test(
    'maps plain-language copy for rollback, deferral, failure, and unavailable',
    () async {
      final rolledBack = UpdatesController(
        getStatus: () async => makeStatus(
          state: UpdatePhase.rolledBack,
          rolledBack: true,
          message:
              "The last update didn't start properly, so Quark went back to the "
              'previous version and kept your files safe.',
        ),
        listJobs: ({required kinds}) async => const [],
        events: () => const Stream.empty(),
      );
      addTearDown(rolledBack.dispose);
      await rolledBack.load();
      expect(rolledBack.visualState, QuarkUpdateState.rolledBack);
      expect(rolledBack.statusHeadline, 'Returned to previous version');
      expect(rolledBack.statusMessage, contains('kept your files safe'));

      final unavailable = UpdatesController(
        getStatus: () async => makeStatus(
          available: false,
          reason: 'unsupported_os',
          enabled: false,
          state: UpdatePhase.unavailable,
          message: "Automatic updates aren't available on this device.",
        ),
        listJobs: ({required kinds}) async => const [],
        events: () => const Stream.empty(),
      );
      addTearDown(unavailable.dispose);
      await unavailable.load();
      expect(unavailable.visualState, QuarkUpdateState.unavailable);
      expect(unavailable.statusHeadline, 'Managed outside Quark');
      expect(
        unavailable.unavailableMessage,
        Errors.updatesUnavailable('unsupported_os'),
      );
      expect(unavailable.canCheckNow, isFalse);

      final idleOn = UpdatesController(
        getStatus: () async => makeStatus(
          enabled: true,
          quietHour: 3,
          state: UpdatePhase.idle,
          message: 'Automatic updates are on and will check around 3:00 AM.',
        ),
        listJobs: ({required kinds}) async => const [],
        events: () => const Stream.empty(),
      );
      addTearDown(idleOn.dispose);
      await idleOn.load();
      expect(
        idleOn.scheduleSummary,
        contains('Quark will install updates overnight around 3:00 AM'),
      );
    },
  );

  test(
    'saves toggle and quiet hour and surfaces Errors copy on failure',
    () async {
      final calls = <(bool, int?)>[];
      var shouldFail = false;
      final controller = UpdatesController(
        getStatus: () async => makeStatus(enabled: false, quietHour: 3),
        updateSettings: ({required enabled, quietHour, timeZone}) async {
          calls.add((enabled, quietHour));
          if (shouldFail) throw const ApiException(500);
          return makeStatus(enabled: enabled, quietHour: quietHour ?? 3);
        },
        listJobs: ({required kinds}) async => const [],
        events: () => const Stream.empty(),
        timeZone: () async => 'UTC',
      );
      addTearDown(controller.dispose);

      await controller.load();
      await controller.setEnabled(true);
      expect(calls, [(true, 3)]);
      expect(controller.enabled, isTrue);
      expect(controller.settingsError, isNull);

      await controller.setQuietHour(22);
      expect(calls.last, (true, 22));
      expect(controller.quietHour, 22);

      shouldFail = true;
      await controller.setQuietHour(4);
      expect(
        controller.settingsError,
        Errors.message(const ApiException(500), 'save the quiet time'),
      );
    },
  );

  group('time zone (#5931)', () {
    UpdatesController make(
      UpdateStatus status, [
      List<(bool, int?, String?)>? calls,
    ]) {
      final controller = UpdatesController(
        getStatus: () async => status,
        updateSettings: ({required enabled, quietHour, timeZone}) async {
          calls?.add((enabled, quietHour, timeZone));
          return makeStatus(
            enabled: enabled,
            quietHour: quietHour ?? 3,
            timeZone: timeZone ?? status.timeZone,
          );
        },
        listJobs: ({required kinds}) async => const [],
        events: () => const Stream.empty(),
        timeZone: () async => 'America/Los_Angeles',
      );
      addTearDown(controller.dispose);
      return controller;
    }

    test('goes with turning on and the hour, not with turning off', () async {
      final calls = <(bool, int?, String?)>[];
      final controller = make(makeStatus(enabled: false, timeZone: ''), calls);
      await controller.load();
      expect(controller.timeZoneNote, isNull);

      await controller.setEnabled(true);
      await controller.setQuietHour(14);
      await controller.setEnabled(false);
      expect(calls, [
        (true, 3, 'America/Los_Angeles'),
        (true, 14, 'America/Los_Angeles'),
        (false, 14, null),
      ]);
    });

    test('names UTC until the admin asks for their own time', () async {
      final calls = <(bool, int?, String?)>[];
      final controller = make(makeStatus(quietHour: 14, timeZone: ''), calls);
      await controller.load();
      expect(calls, isEmpty);
      expect(controller.scheduleSummary, contains('around 2:00 PM UTC'));
      expect(controller.quietHourOptions[14].label, '2:00 PM UTC');
      expect(controller.timeZoneNote, contains('2:00 PM where you are'));

      await controller.useLocalTime();
      expect(calls, [(true, 14, 'America/Los_Angeles')]);
      expect(controller.timeZoneNote, isNull);
      expect(controller.scheduleSummary, isNot(contains('UTC')));
    });

    test('says the device restarts only where Quark restarts it', () async {
      for (final enabled in [true, false]) {
        final now = make(makeStatus(enabled: enabled, timeZone: 'Etc/GMT+8'));
        await now.load();
        expect(
          now.scheduleSummary,
          allOf(contains('the device'), contains('3:00 AM'), contains('away')),
        );
        final older = make(makeStatus(enabled: enabled));
        await older.load();
        expect(older.scheduleSummary, isNot(contains('restart')));
        expect(older.timeZoneNote, isNull);
      }
    });
  });

  test('triggers manual check and postpones active check job', () async {
    var triggered = 0;
    final canceled = <int>[];
    var active = false;

    final controller = UpdatesController(
      getStatus: () async => makeStatus(
        state: active ? UpdatePhase.checking : UpdatePhase.upToDate,
        message: active ? 'Checking for updates...' : 'Quark is up to date.',
      ),
      triggerCheck: () async {
        triggered++;
        active = true;
        return 15;
      },
      listJobs: ({required kinds}) async => active
          ? [makeJob(id: 15, status: JobStatus.running, trigger: 'manual')]
          : [makeJob(id: 15, status: JobStatus.canceled, trigger: 'manual')],
      cancelJob: (id) async {
        canceled.add(id);
        active = false;
        return makeJob(id: id, status: JobStatus.canceled, trigger: 'manual');
      },
      events: () => const Stream.empty(),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.canCheckNow, isTrue);
    expect(controller.canDeferActive, isFalse);

    await controller.checkNow();
    expect(triggered, 1);
    expect(controller.visualState, QuarkUpdateState.installing);
    expect(controller.canDeferActive, isTrue);
    expect(controller.canCheckNow, isFalse);

    await controller.deferActiveUpdate();
    expect(canceled, [15]);
    expect(controller.canDeferActive, isFalse);
    expect(controller.activityItems.single.statusLabel, 'Postponed');
  });

  test(
    'refreshes on admin update events and ignores unrelated job events',
    () async {
      final eventStream = StreamController<FileEvent>.broadcast();
      addTearDown(eventStream.close);

      var loads = 0;
      final controller = UpdatesController(
        getStatus: () async {
          loads++;
          return makeStatus();
        },
        listJobs: ({required kinds}) async => const [],
        events: () => eventStream.stream,
      );
      addTearDown(controller.dispose);

      controller.startListening();
      await controller.load();
      expect(loads, 1);

      eventStream.add(
        const FileEvent(
          kind: 'job_completed',
          path: '',
          data: {'kind': JobKinds.videoTranscode},
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(loads, 1);

      eventStream.add(
        const FileEvent(kind: 'auto_update_status_changed', path: ''),
      );
      await Future<void>.delayed(Duration.zero);
      expect(loads, 2);

      eventStream.add(
        const FileEvent(
          kind: 'job_progress',
          path: '',
          data: {'kind': JobKinds.autoUpdate},
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(loads, 3);
    },
  );

  test('marks disconnected and records Errors copy when unreachable', () async {
    final controller = UpdatesController(
      getStatus: () async => throw http.ClientException('Connection refused'),
      listJobs: ({required kinds}) async => const [],
      events: () => const Stream.empty(),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.isDisconnected, isTrue);
    expect(controller.loadError, quarkDisconnectedInline);
  });

  group('restarting the device', () {
    UpdatesController restarting({
      required Future<UpdateStatus> Function() getStatus,
      Future<void> Function()? restartDevice,
      Duration restartTimeout = const Duration(seconds: 5),
    }) {
      final controller = UpdatesController(
        getStatus: getStatus,
        restart: RestartController(
          getStatus: () async =>
              const RestartStatus(available: true, restartsDevice: true),
          getUpdateStatus: getStatus,
          restart: restartDevice ?? () async {},
          devicePollInterval: const Duration(milliseconds: 1),
          deviceTimeout: restartTimeout,
        ),
        listJobs: ({required kinds}) async => const [],
        events: () => const Stream.empty(),
      );
      addTearDown(controller.dispose);
      return controller;
    }

    UpdateStatus staged() => makeStatus(state: UpdatePhase.staged, message: '');

    test('is offered only while an update is staged', () async {
      for (final phase in UpdatePhase.values) {
        final controller = restarting(
          getStatus: () async => makeStatus(state: phase),
        );
        await controller.load();
        expect(
          controller.canRestartDevice,
          phase == UpdatePhase.staged,
          reason: phase.name,
        );
      }
    });

    test('the staged copy names the device', () async {
      final controller = restarting(getStatus: () async => staged());
      await controller.load();
      expect(controller.statusMessage, contains('when the device restarts'));
    });

    test('waits through the outage until the update is finished', () async {
      final answers = <Future<UpdateStatus> Function()>[
        () async => staged(),
        () async => staged(),
        () async => staged(),
        () async => throw const ApiException(502, 'load update status'),
        () async => staged(),
      ];
      var requests = 0;
      var restarts = 0;
      final controller = restarting(
        getStatus: () => requests < answers.length
            ? answers[requests++]()
            : Future.value(makeStatus(installedVersion: '0.43.0')),
        restartDevice: () async => restarts++,
      );
      await controller.load();
      await controller.restart.load();
      final done = controller.restartDevice();
      expect(controller.isRestartingDevice, isTrue);
      expect(controller.canRestartDevice, isFalse);
      expect(controller.canCheckNow, isFalse);
      expect(controller.visualState, QuarkUpdateState.installing);
      expect(controller.statusHeadline, 'Restarting the device');
      await controller.load();
      await controller.restartDevice();
      await done;

      expect(restarts, 1);
      expect(requests, answers.length);
      expect(controller.isRestartingDevice, isFalse);
      expect(controller.isDisconnected, isFalse);
      expect(controller.statusActionError, isNull);
      expect(controller.visualState, QuarkUpdateState.upToDate);
      expect(controller.installedVersionLabel, 'v0.43.0');
    });

    test('shows when the device undid the update', () async {
      var restarted = false;
      final controller = restarting(
        getStatus: () async => restarted
            ? makeStatus(state: UpdatePhase.rolledBack, rolledBack: true)
            : staged(),
        restartDevice: () async => restarted = true,
      );
      await controller.load();
      await controller.restart.load();
      await controller.restartDevice();
      expect(controller.visualState, QuarkUpdateState.rolledBack);
      expect(controller.statusActionError, isNull);
    });

    test('says so when the request is refused', () async {
      const refusal = ApiException(500, 'restart the device');
      final controller = restarting(
        getStatus: () async => staged(),
        restartDevice: () async => throw refusal,
      );
      await controller.load();
      await controller.restart.load();
      await controller.restartDevice();
      expect(controller.isRestartingDevice, isFalse);
      expect(controller.statusActionError, Errors.message(refusal, 'restart'));
      expect(controller.canRestartDevice, isTrue);
    });

    test('gives up when the update never finishes', () async {
      final controller = restarting(
        getStatus: () async => staged(),
        restartTimeout: const Duration(milliseconds: 20),
      );
      await controller.load();
      await controller.restart.load();
      await controller.restartDevice();
      expect(controller.statusActionError, Errors.deviceRestartDidNotFinish);
    });
  });
}
