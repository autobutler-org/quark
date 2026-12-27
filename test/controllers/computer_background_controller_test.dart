import 'dart:ui' show AppExitResponse, AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/computer_background_controller.dart';
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/services/computer_background.dart';

import '../support/computer_backup_fakes.dart';

/// Quark going on with its window closed (#5578).
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const docs = '/home/ada/Documents';

  late ComputerBackupBench bench;
  late FakeBackground computer;
  late ComputerBackupController backup;
  late ComputerBackgroundController controller;
  late int quits;
  late List<bool> visible;

  setUp(() {
    bench = ComputerBackupBench()..backUp([docs]);
    computer = FakeBackground();
    backup = bench.build();
    addTearDown(backup.dispose);
    quits = 0;
    visible = [];
    controller = ComputerBackgroundController(
      backup: backup,
      computer: computer,
      quit: () => quits++,
    );
    addTearDown(controller.stop);
  });

  void keepRunning() =>
      bench.settings = bench.settings.copyWith(keepRunning: true);

  Future<void> start({bool isHidden = false}) async {
    controller.start(isHidden: isHidden, onVisible: visible.add);
    if (!isHidden) await backup.load();
    await pumpEventQueue();
  }

  test('is off until chosen: closing the window quits', () async {
    await start();
    expect(computer.startsAtLogin, isFalse);
    expect(await controller.requestExit(), AppExitResponse.exit);
    expect(computer.isVisible, isTrue);
  });

  test(
    'once chosen it starts at login, and closing hides the window',
    () async {
      await start();
      await backup.setKeepRunning(true);
      await pumpEventQueue();
      expect(bench.settings.keepRunning, isTrue);
      expect(computer.startsAtLogin, isTrue);

      expect(await controller.requestExit(), AppExitResponse.cancel);
      expect(computer.isVisible, isFalse);
      expect(visible, [false]);
      expect(computer.notice, isNotNull);
      expect(computer.isNoticeQuiet, isFalse);
      expect(quits, 0);
    },
  );

  test('either setting going off takes the entry away', () async {
    keepRunning();
    await start();
    expect(computer.startsAtLogin, isTrue);
    await backup.setKeepRunning(false);
    await pumpEventQueue();
    expect(computer.startsAtLogin, isFalse);

    await backup.setKeepRunning(true);
    await backup.setEnabled(false, pick: (_, _, _) async => null);
    await pumpEventQueue();
    expect(computer.startsAtLogin, isFalse);
    expect(await controller.requestExit(), AppExitResponse.exit);
  });

  test(
    'signing out takes the entry away, and signing in puts it back',
    () async {
      keepRunning();
      await start();
      final account = bench.account;
      bench.account = null;
      await backup.load();
      await pumpEventQueue();
      expect(computer.startsAtLogin, isFalse);
      bench.account = account;
      await backup.load();
      await pumpEventQueue();
      expect(computer.startsAtLogin, isTrue);
    },
  );

  test('says again where Quark is at every start', () async {
    keepRunning();
    await start();
    expect(computer.entryWrites, 1);
  });

  test('started at login it stays without a window, and says so', () async {
    keepRunning();
    await start(isHidden: true);
    expect(controller.isHidden, isTrue);
    expect(computer.isNoticeQuiet, isTrue);
    expect(quits, 0);
  });

  test('started at login with nothing to do, it quits', () async {
    await start(isHidden: true);
    expect(quits, greaterThan(0));
    expect(computer.startsAtLogin, isFalse);
  });

  test('started at login signed out, it quits and keeps the entry', () async {
    computer.startsAtLogin = true;
    bench.account = null;
    await start(isHidden: true);
    expect(quits, 1);
    expect(computer.startsAtLogin, isTrue);
  });

  test('the notice opens the window, or quits', () async {
    keepRunning();
    await start();
    await controller.requestExit();

    computer.notice!(BackgroundNoticeChoice.open);
    expect(computer.isVisible, isTrue);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
    expect(controller.isHidden, isTrue);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
    expect(controller.isHidden, isFalse);
    expect(visible, [false, true]);
    expect(computer.notice, isNull);

    await controller.requestExit();
    computer.notice!(BackgroundNoticeChoice.quit);
    await pumpEventQueue();
    expect(quits, 1);
  });

  test('makes room for a newer Quark, and takes the notice along', () async {
    keepRunning();
    await start(isHidden: true);
    expect(computer.notice, isNotNull);

    computer.makeRoom!();
    await pumpEventQueue();
    expect(computer.notice, isNull);
    expect(quits, 1);
    expect(computer.startsAtLogin, isTrue);
  });

  test('a computer that has no way to do it is never asked', () async {
    computer.isSupported = false;
    keepRunning();
    await start();
    expect(controller.isSupported, isFalse);
    expect(computer.entryWrites, 0);
    expect(await controller.requestExit(), AppExitResponse.exit);
  });

  test('Quit in a Mac\'s menu quits, also while it keeps running', () async {
    keepRunning();
    await start();
    computer.isQuitting = true;
    expect(await controller.requestExit(), AppExitResponse.exit);
    expect(visible, isEmpty);
    expect(computer.startsAtLogin, isTrue);
  });

  test('a window that cannot be hidden is closed', () async {
    keepRunning();
    await start();
    computer.hideError = Exception('no runner');
    expect(await controller.requestExit(), AppExitResponse.exit);
    expect(controller.isHidden, isFalse);
  });
}
