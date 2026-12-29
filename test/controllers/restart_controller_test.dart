import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/restart_controller.dart';
import 'package:quark/models/restart_status.dart';
import 'package:quark/models/update_status.dart';
import 'package:quark/utils/error_text.dart';

/// [answers] says, per version request, whether the Quark answers; past the
/// end it always does.
RestartController _controllerFor(
  RestartStatus status, {
  Future<void> Function()? restart,
  List<bool> answers = const [],
  void Function()? onVersionRequest,
}) {
  var requests = 0;
  return RestartController(
    getStatus: () async => status,
    getUpdateStatus: () async => throw const ApiException(500, 'updates'),
    restart: restart ?? () async {},
    getInstalledVersion: () async {
      onVersionRequest?.call();
      final answered = requests < answers.length ? answers[requests] : true;
      requests++;
      if (!answered) throw const ApiException(502, 'get version');
      return <String, dynamic>{};
    },
    exitPause: Duration.zero,
    pollInterval: const Duration(milliseconds: 1),
    timeout: const Duration(milliseconds: 20),
  );
}

void main() {
  test('is available when the Quark says so', () async {
    final controller = _controllerFor(const RestartStatus(available: true));
    expect(controller.isAvailable, isFalse);
    await controller.load();
    expect(controller.isAvailable, isTrue);
  });

  test('is not available when nothing starts the Quark again', () async {
    final controller = _controllerFor(
      const RestartStatus(
        available: false,
        reason: RestartStatus.notSupervised,
      ),
    );
    await controller.load();
    expect(controller.isAvailable, isFalse);
  });

  test('a load failure keeps the section hidden', () async {
    final controller = RestartController(
      getStatus: () async => throw const ApiException(500, 'load restart'),
    );
    await controller.load();
    expect(controller.isAvailable, isFalse);
    expect(controller.error, isNull);
  });

  test('waits until the Quark answers again', () async {
    var versionRequests = 0;
    final controller = _controllerFor(
      const RestartStatus(available: true),
      answers: [false, false],
      onVersionRequest: () => versionRequests++,
    );
    final restarting = controller.restart();
    expect(controller.isWorking, isTrue);
    await restarting;
    expect(versionRequests, 3);
    expect(controller.isRestarting, isFalse);
    expect(controller.outcome, 'Quark is back.');
    expect(controller.error, isNull);
  });

  test('is restarting between the request and the answer', () async {
    final controller = _controllerFor(
      const RestartStatus(available: true),
      answers: [false],
    );
    final seen = <bool>[];
    controller.addListener(() => seen.add(controller.isRestarting));
    await controller.restart();
    expect(seen, contains(isTrue));
    expect(controller.isRestarting, isFalse);
  });

  test('a Quark that never answers becomes copy from Errors', () async {
    final controller = _controllerFor(
      const RestartStatus(available: true),
      answers: List.filled(100, false),
    );
    await controller.restart();
    expect(controller.outcome, isNull);
    expect(controller.isRestarting, isFalse);
    expect(controller.error, Errors.restartDidNotFinish);
  });

  test(
    'a refused restart becomes copy from Errors and does not wait',
    () async {
      var versionRequests = 0;
      final controller = _controllerFor(
        const RestartStatus(available: true),
        restart: () async => throw const MessageException(
          'an update or restart is already in progress',
        ),
        onVersionRequest: () => versionRequests++,
      );
      await controller.restart();
      expect(
        controller.error,
        Errors.message(
          const MessageException('an update or restart is already in progress'),
          'restart',
        ),
      );
      expect(controller.isWorking, isFalse);
      expect(controller.isRestarting, isFalse);
      expect(versionRequests, 0);
    },
  );

  test('reads what restarts, and an older Quark restarts itself', () {
    RestartStatus parse(Map<String, dynamic> extra) =>
        RestartStatus.fromJson({'available': true, 'reason': '', ...extra});
    expect(parse({'restarts': 'device'}).restartsDevice, isTrue);
    expect(parse({'restarts': 'quark'}).restartsDevice, isFalse);
    expect(parse({}).restartsDevice, isFalse);
  });

  group('restarting the device', () {
    UpdateStatus update(UpdatePhase state, {bool busy = false}) => UpdateStatus(
      available: true,
      enabled: true,
      quietHour: 3,
      state: state,
      message: '',
      installedVersion: '0.42.0',
      busy: busy,
    );

    /// [ids] are the processes that answer in turn, null while the device is
    /// off; [updates] likewise, starting with the load. The last one repeats.
    RestartController deviceController({
      bool device = true,
      List<String?> ids = const ['old', 'new'],
      required List<UpdateStatus?> updates,
      Future<void> Function()? restart,
    }) {
      T next<T extends Object>(List<T?> answers, int i) =>
          answers[i < answers.length ? i : answers.length - 1] ??
          (throw const ApiException(502, 'off'));
      var idRequests = 0;
      var updateRequests = 0;
      final controller = RestartController(
        getStatus: () async =>
            RestartStatus(available: true, restartsDevice: device),
        getUpdateStatus: () async => next(updates, updateRequests++),
        getInstanceId: () async => next(ids, idRequests++),
        getInstalledVersion: () async => null,
        restart: restart ?? () async {},
        exitPause: Duration.zero,
        devicePollInterval: const Duration(milliseconds: 1),
        deviceTimeout: const Duration(milliseconds: 100),
      );
      addTearDown(controller.dispose);
      return controller;
    }

    test('the confirmation says what goes down and what finishes', () async {
      final idle = deviceController(updates: [update(UpdatePhase.upToDate)]);
      await idle.load();
      expect(idle.confirmation, contains('device will be off for a few min'));
      expect(idle.confirmation, isNot(contains('update')));
      expect(idle.confirmation, isNot(contains('right now')));

      final waiting = deviceController(
        updates: [update(UpdatePhase.staged, busy: true)],
      );
      await waiting.load();
      expect(waiting.confirmation, contains('will finish installing'));
      expect(waiting.confirmation, contains('right now'));

      final older = deviceController(
        device: false,
        updates: [update(UpdatePhase.staged)],
      );
      await older.load();
      expect(older.confirmation, contains('for a few seconds'));
      expect(older.confirmation, isNot(contains('will finish installing')));
    });

    test('answers from the old process do not count as back', () async {
      final controller = deviceController(
        ids: ['old', 'old', 'old', null, 'new'],
        updates: [update(UpdatePhase.upToDate)],
      );
      await controller.load();
      await controller.restart();
      expect(controller.outcome, 'The device is back.');
      expect(controller.error, isNull);
    });

    test('says whether a waiting update was installed or undone', () async {
      for (final (phase, copy) in [
        (UpdatePhase.upToDate, 'the update is installed'),
        (UpdatePhase.rolledBack, 'went back to the previous version'),
      ]) {
        final controller = deviceController(
          updates: [
            update(UpdatePhase.staged),
            update(UpdatePhase.staged),
            null,
            update(UpdatePhase.staged),
            update(phase),
          ],
        );
        await controller.load();
        await controller.restart();
        expect(controller.outcome, contains(copy));
        expect(controller.isUpdateWaiting, isFalse);
      }
    });

    test('a refused reboot is an error and is not waited for', () async {
      final controller = deviceController(
        updates: [update(UpdatePhase.staged)],
        restart: () async => throw const ApiException(500, 'restart'),
      );
      await controller.load();
      await controller.restart();
      expect(
        controller.error,
        Errors.message(const ApiException(500, 'restart'), 'restart'),
      );
      expect(controller.outcome, isNull);
      expect(controller.isBusy, isFalse);
    });

    test('a device that never comes back becomes copy from Errors', () async {
      final controller = deviceController(
        ids: ['old'],
        updates: [update(UpdatePhase.upToDate)],
      );
      await controller.load();
      await controller.restart();
      expect(controller.error, Errors.deviceRestartDidNotFinish);
    });
  });
}
