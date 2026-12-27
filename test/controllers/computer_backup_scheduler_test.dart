import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/controllers/computer_backup_scheduler.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_folder_watcher.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show ConnectionMode, UploadTarget;

import '../support/computer_backup_fakes.dart';

/// When folder backup runs by itself (#5575), on a clock the test moves.
void main() {
  const docs = '/home/ada/Documents';

  late ComputerBackupBench bench;
  late FakeWatcher watcher;
  late _Changes connection;
  late _Changes account;
  late ComputerBackupController controller;
  late ComputerBackupScheduler scheduler;
  var mode = ConnectionMode.local;

  setUp(() {
    bench = ComputerBackupBench();
    watcher = FakeWatcher();
    connection = _Changes();
    account = _Changes();
    mode = ConnectionMode.local;
  });

  Future<void> pass(WidgetTester tester, Duration time) async {
    await tester.pump(time);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  }

  Future<void> start(WidgetTester tester) async {
    bench.clock = tester.binding.clock.now;
    controller = bench.build();
    scheduler = ComputerBackupScheduler(
      controller: controller,
      watcher: () => watcher,
      conditions: bench.conditions,
      connectionChanges: connection,
      connectionMode: () => mode,
      accountChanges: account,
      now: tester.binding.clock.now,
    )..start();
    addTearDown(scheduler.stop);
    await pass(tester, Duration.zero);
  }

  /// Runs [body] with the scheduler started, and stops it before the test
  /// looks for timers left behind.
  void scheduled(String what, Future<void> Function(WidgetTester) body) =>
      testWidgets(what, (tester) async {
        await body(tester);
        await scheduler.stop();
        await pass(tester, Duration.zero);
      });

  int micros(WidgetTester tester) =>
      tester.binding.clock.now().microsecondsSinceEpoch;

  scheduled('reads every folder at the start and every six hours', (
    tester,
  ) async {
    bench
      ..backUp([docs])
      ..computer.put('$docs/a.txt', 'a');
    await start(tester);
    expect(watcher.folders, [docs]);
    expect(bench.quark.files.values, ['a']);
    expect(bench.computer.scans, 1);

    await pass(tester, const Duration(hours: 5, minutes: 59));
    expect(bench.computer.scans, 1);
    await pass(tester, const Duration(minutes: 2));
    expect(bench.computer.scans, 2);
  });

  scheduled('sends a changed file after half a minute of quiet', (
    tester,
  ) async {
    bench.backUp([docs]);
    await start(tester);
    for (final content in ['h', 'he', 'hello']) {
      bench.computer.put('$docs/a.txt', content, modified: micros(tester));
      watcher.onChanged!({'$docs/a.txt'});
      await pass(tester, const Duration(seconds: 20));
      expect(bench.quark.files, isEmpty);
    }
    await pass(tester, const Duration(seconds: 11));

    expect(bench.quark.files.values, ['hello']);
    expect(bench.quark.created, hasLength(1));
    expect(bench.computer.scans, 1, reason: 'it looked at one file');
  });

  scheduled('sends a file that keeps changing every ten minutes', (
    tester,
  ) async {
    bench.backUp([docs]);
    await start(tester);
    var saves = 0;
    for (var minute = 0; minute < 30; minute++) {
      bench.computer.put(
        '$docs/a.txt',
        'save $minute',
        modified: micros(tester),
      );
      watcher.onChanged!({'$docs/a.txt'});
      saves++;
      await pass(tester, const Duration(minutes: 1));
    }

    expect(saves, 30);
    expect(bench.quark.created, hasLength(3));
    await pass(tester, const Duration(minutes: 10));
    expect(bench.quark.files.values, ['save 29']);
  });

  scheduled('watches and reads a folder again once it was chosen again', (
    tester,
  ) async {
    bench
      ..backUp([docs])
      ..computer.put('$docs/a.txt', 'a')
      ..computer.states[docs] = ComputerFolderState.unreadable;
    await start(tester);
    expect(bench.quark.files, isEmpty);
    expect(bench.computer.scans, 1);

    watcher.folders = const [];
    bench.computer
      ..states.clear()
      ..chosen = docs;
    await controller.chooseFolderAgain(docs);
    await pass(tester, Duration.zero);
    expect(watcher.folders, [docs]);
    expect(bench.computer.scans, 2);
    expect(bench.quark.files.values, ['a']);
  });

  scheduled('watches only once it is on and the folder agreed to', (
    tester,
  ) async {
    bench.computer
      ..put('$docs/a.txt', 'a')
      ..chosen = docs;
    bench.picked = const UploadTarget(
      serial: '',
      name: 'Built-in storage',
      mountPoint: '/',
      isInternal: true,
    );
    await start(tester);
    expect(watcher.folders, isEmpty);
    await pass(tester, const Duration(days: 1));
    expect(bench.computer.scans, 0);

    await controller.setEnabled(true, pick: (_, _, _) async => null);
    await controller.addFolder();
    await controller.run();
    expect(controller.status.phase, ComputerBackupPhase.confirmCopy);
    await pass(tester, const Duration(days: 1));
    expect(bench.quark.files, isEmpty);
    expect(watcher.folders, isEmpty);

    unawaited(controller.confirmCopy());
    await pass(tester, Duration.zero);
    expect(watcher.folders, [docs]);

    await controller.setEnabled(false, pick: (_, _, _) async => null);
    await pass(tester, Duration.zero);
    expect(watcher.folders, isEmpty);
    final scans = bench.computer.scans;
    await pass(tester, const Duration(days: 1));
    expect(bench.computer.scans, scans);
  });

  scheduled('reads every folder after the computer wakes', (tester) async {
    bench.backUp([docs]);
    await start(tester);
    bench.conditions.wake();
    await pass(tester, Duration.zero);
    expect(bench.computer.scans, 2);
  });

  scheduled('reads every folder each quarter of an hour once no more can be '
      'watched', (tester) async {
    bench.backUp([docs]);
    await start(tester);
    watcher.onLimit!();
    await pass(tester, Duration.zero);
    final scans = bench.computer.scans;
    await pass(tester, const Duration(minutes: 14));
    expect(bench.computer.scans, scans);
    await pass(tester, const Duration(minutes: 2));
    expect(bench.computer.scans, scans + 1);
  });

  scheduled('reads every folder rather than thousands of files', (
    tester,
  ) async {
    bench.backUp([docs]);
    await start(tester);
    watcher.onChanged!({for (var i = 0; i < 6000; i++) '$docs/$i.txt'});
    await pass(tester, const Duration(seconds: 31));
    expect(bench.computer.scans, 2);
    expect(bench.computer.looks, isEmpty);
  });

  scheduled('goes on when the Quark is back in reach', (tester) async {
    bench
      ..backUp([docs])
      ..computer.put('$docs/a.txt', 'a')
      ..quark.down = http.ClientException('down');
    await start(tester);
    expect(bench.quark.files, isEmpty);
    await pass(tester, const Duration(minutes: 5));

    bench.quark.down = null;
    mode = ConnectionMode.offline;
    connection.happened();
    await pass(tester, Duration.zero);
    expect(bench.quark.files, isEmpty);
    mode = ConnectionMode.local;
    connection.happened();
    await pass(tester, Duration.zero);
    expect(bench.quark.files, hasLength(1));
  });

  scheduled('tries again after a while, without being told', (tester) async {
    bench
      ..backUp([docs])
      ..computer.put('$docs/a.txt', 'a')
      ..quark.down = http.ClientException('down');
    await start(tester);
    bench.quark.down = null;
    await pass(tester, const Duration(minutes: 14));
    expect(bench.quark.files, isEmpty);
    await pass(tester, const Duration(minutes: 2));
    expect(bench.quark.files, hasLength(1));
  });

  scheduled('goes on when the network is no longer metered', (tester) async {
    bench
      ..backUp([docs])
      ..computer.put('$docs/a.txt', 'a')
      ..conditions.set(isMetered: true);
    await start(tester);
    expect(controller.status.phase, ComputerBackupPhase.waitingForNetwork);
    expect(bench.quark.files, isEmpty);

    bench.conditions.set(isMetered: false);
    await pass(tester, Duration.zero);
    expect(bench.quark.files, hasLength(1));
  });

  scheduled('watches nothing of an account that signed out', (tester) async {
    bench.backUp([docs]);
    await start(tester);
    bench.account = null;
    account.happened();
    await pass(tester, Duration.zero);
    expect(watcher.folders, isEmpty);
  });

  test('does nothing where folder backup is not offered', () {
    bench.backUp([docs]);
    final controller = bench.build(isSupported: false);
    ComputerBackupScheduler(
      controller: controller,
      watcher: () => throw StateError('made'),
      conditions: bench.conditions,
      connectionChanges: connection,
      accountChanges: account,
    ).start();
  });
}

/// A watcher that reports what the test says.
class FakeWatcher implements ComputerFolderWatcher {
  List<String> folders = [];
  void Function(Set<String> paths)? onChanged;
  void Function()? onLimit;

  @override
  Future<void> watch(
    List<String> folders, {
    required void Function(Set<String> paths) onChanged,
    required void Function() onLimit,
  }) async {
    this.folders = folders;
    this.onChanged = onChanged;
    this.onLimit = onLimit;
  }

  @override
  Future<void> stop() async => folders = [];
}

class _Changes extends ChangeNotifier {
  void happened() => notifyListeners();
}
