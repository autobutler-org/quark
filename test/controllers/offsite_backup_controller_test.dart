import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/offsite_backup_controller.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/services/events_service.dart';

/// #5387: the off-site copy's status, setting it up, starting a copy,
/// turning it off, and reading it again on a backup event. The Quark is a
/// fake.
void main() {
  const off = OffsiteBackupStatus(
    configured: false,
    state: OffsiteCopyState.notSetUp,
  );
  const waiting = OffsiteBackupStatus(
    configured: true,
    state: OffsiteCopyState.waiting,
  );
  const copying = OffsiteBackupStatus(
    configured: true,
    state: OffsiteCopyState.copying,
  );
  const settings = OffsiteBackupSettings(
    provider: 's3',
    endpoint: 's3.example.com',
    bucket: 'family',
    schedule: 'overnight',
    speed: 'faster',
  );

  late OffsiteBackupStatus onQuark;
  late int reads;
  late List<String> calls;
  late StreamController<FileEvent> events;
  Object? refuse;

  OffsiteBackupController build() {
    final controller = OffsiteBackupController(
      get: () async {
        reads++;
        return onQuark;
      },
      save: (settings, {required password}) async {
        calls.add('save ${settings.bucket} $password');
        if (refuse case final error?) throw error;
        return onQuark = waiting;
      },
      remove: ({required password}) async {
        calls.add('remove $password');
        if (refuse case final error?) throw error;
        onQuark = off;
      },
      backUpNow: () async {
        calls.add('backUpNow');
        if (refuse case final error?) throw error;
        onQuark = copying;
      },
      events: events.stream,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() {
    onQuark = off;
    reads = 0;
    calls = [];
    refuse = null;
    events = StreamController<FileEvent>.broadcast(sync: true);
    addTearDown(events.close);
  });

  test('loads the status', () async {
    final controller = build();
    expect(controller.status, isNull);

    final loading = controller.load();
    expect(controller.isLoading, isTrue);
    await loading;

    expect(controller.isLoading, isFalse);
    expect(controller.status, off);
    expect(controller.error, isNull);
  });

  test('a failed read keeps the last status and reports the error', () async {
    onQuark = waiting;
    var fail = false;
    final controller = OffsiteBackupController(
      get: () async => fail ? throw Exception('down') : onQuark,
      events: events.stream,
    );
    addTearDown(controller.dispose);
    await controller.load();

    fail = true;
    await controller.load();

    expect(controller.status, waiting);
    expect(controller.error, isA<Exception>());
    expect(controller.isLoading, isFalse);
  });

  test('saving shows the Quark\'s answer', () async {
    final controller = build();
    await controller.load();

    await controller.save(settings, password: 'pw');

    expect(calls, ['save family pw']);
    expect(controller.status, waiting);
  });

  test('a refused save throws to the dialog and changes nothing', () async {
    final controller = build();
    await controller.load();
    refuse = Exception('keys');

    await expectLater(
      controller.save(settings, password: 'pw'),
      throwsException,
    );

    expect(controller.status, off);
  });

  test('Back up now starts a copy and reads the status again', () async {
    onQuark = waiting;
    final controller = build();
    await controller.load();

    final acting = controller.backUpNow();
    expect(controller.isWorking, isTrue);
    await acting;

    expect(calls, ['backUpNow']);
    expect(controller.isWorking, isFalse);
    expect(controller.status, copying);
  });

  test('turning it off reads the status again', () async {
    onQuark = waiting;
    final controller = build();
    await controller.load();

    await controller.turnOff(password: 'pw');

    expect(calls, ['remove pw']);
    expect(controller.status, off);
  });

  test('a refused turn off throws to the dialog and changes nothing', () async {
    onQuark = waiting;
    final controller = build();
    await controller.load();
    refuse = Exception('password');

    await expectLater(controller.turnOff(password: 'pw'), throwsException);

    expect(controller.status, waiting);
    expect(controller.error, isNull);
  });

  test('a refused action reports the error and keeps the status', () async {
    onQuark = waiting;
    final controller = build();
    await controller.load();
    refuse = Exception('busy');

    await controller.backUpNow();

    expect(controller.error, isA<Exception>());
    expect(controller.status, waiting);
    expect(controller.isWorking, isFalse);
  });

  test('reads again when a backup starts, ends or is rescheduled', () async {
    final controller = build();
    await controller.load();
    expect(reads, 1);

    for (final kind in [
      'backup_started',
      'backup_completed',
      'backup_failed',
      'backup_schedule_changed',
      'resync',
    ]) {
      events.add(FileEvent(kind: kind, path: ''));
    }
    events.add(const FileEvent(kind: 'upload', path: '/a'));
    await pumpEventQueue();

    expect(reads, 6);
    expect(controller.status, off);
  });
}
