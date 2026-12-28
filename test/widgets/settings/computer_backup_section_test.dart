import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/computer_background_controller.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/widgets/settings/computer_backup_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/computer_backup_fakes.dart';
import '../../support/tap_target_guidelines.dart';

/// The Back up folders from this computer section of Settings (#5574), over
/// a computer and a Quark that are fakes.
void main() {
  const docs = '/home/ada/Documents';
  const builtIn = UploadTarget(
    serial: '',
    name: 'Built-in storage',
    mountPoint: '/',
    isInternal: true,
  );

  Finder key(String name) => find.byKey(ValueKey('computer_backup_$name'));

  late ComputerBackupBench bench;
  late FakeBackground computer;
  late int quits;

  setUp(() {
    bench = ComputerBackupBench()..picked = builtIn;
    computer = FakeBackground();
    quits = 0;
  });

  Future<void> pump(WidgetTester tester, {Size size = wideViewport}) async {
    setViewport(tester, size);
    final controller = bench.build();
    final background = ComputerBackgroundController(
      backup: controller,
      computer: computer,
      quit: () => quits++,
    )..start();
    addTearDown(controller.dispose);
    addTearDown(background.stop);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ComputerBackupSection(
              controller: controller,
              background: background,
              pickDevice: (_, initial, _) async => initial,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  for (final (label, size) in [
    ('narrow', narrowViewport),
    ('wide', wideViewport),
  ]) {
    testWidgets('from off to the first copy ($label)', (tester) async {
      bench.computer
        ..put('$docs/a.txt', 'a')
        ..put('$docs/b.txt', 'b')
        ..chosen = docs;
      await pump(tester, size: size);
      expect(key('add'), findsNothing);

      await tap(
        tester,
        find.descendant(of: key('enabled'), matching: find.byType(Switch)),
      );
      await tap(tester, key('shortcut_documents'));
      expect(key('folder_$docs'), findsOneWidget);
      expect(key('shortcut_documents'), findsNothing);
      expect(bench.computer.scans, 0);

      await tap(tester, key('now'));
      expect(find.textContaining('2 files, '), findsOneWidget);
      expect(bench.quark.files, isEmpty);

      await tap(tester, key('accept'));
      expect(
        find.text('All 2 files in these folders are safe'),
        findsOneWidget,
      );
      expect(bench.quark.files, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('says why a folder cannot be added', (tester) async {
    bench
      ..backUp([])
      ..computer.chosen = '/home/ada'
      ..computer.refusal = ComputerFolderRefusal.home;
    await pump(tester);
    await tap(tester, key('add'));

    expect(find.textContaining('your whole home folder'), findsOneWidget);
  });

  testWidgets('asks before a folder is removed or backup is turned off', (
    tester,
  ) async {
    bench.backUp([docs]);
    await pump(tester);

    await tap(tester, key('remove_$docs'));
    expect(find.text('Stop backing up Documents?'), findsOneWidget);
    expect(find.textContaining('stays on your Quark'), findsOneWidget);
    await tap(tester, key('remove_cancel'));
    expect(key('folder_$docs'), findsOneWidget);
    await tap(tester, key('remove_$docs'));
    await tap(tester, key('remove_confirm'));
    expect(key('folder_$docs'), findsNothing);

    final toggle = find.descendant(
      of: key('enabled'),
      matching: find.byType(Switch),
    );
    await tap(tester, toggle);
    await tap(tester, key('off_cancel'));
    expect(bench.settings.enabled, isTrue);
    await tap(tester, toggle);
    await tap(tester, key('off_confirm'));
    expect(bench.settings.enabled, isFalse);
  });

  testWidgets('renames the computer, and says when a name is taken', (
    tester,
  ) async {
    bench.backUp([docs]);
    bench.computer.put('$docs/a.txt', 'a');
    bench.quark.files['users/ada/Computer backup/Den/x.txt'] = 'x';
    await pump(tester);
    await tap(tester, key('now'));

    await tap(tester, key('name'));
    final field = find.byKey(const ValueKey('name_dialog_field'));
    final submit = find.byKey(const ValueKey('name_dialog_submit'));
    await tester.enterText(field, 'Den');
    await tester.pump();
    await tap(tester, submit);
    expect(
      find.textContaining('already has a backup with that name'),
      findsOneWidget,
    );

    await tester.enterText(field, 'Kitchen');
    await tester.pump();
    await tap(tester, submit);
    expect(find.text('Kitchen'), findsOneWidget);
    expect(
      bench.quark.files,
      contains('users/ada/Computer backup/Kitchen/Documents/a.txt'),
    );
  });

  testWidgets('a name taken by another computer offers another one', (
    tester,
  ) async {
    bench.backUp([docs]);
    bench.computer.put('$docs/a.txt', 'a');
    bench.quark.files['users/ada/Computer backup/Ada-Laptop/x.txt'] = 'x';
    await pump(tester);
    await tap(tester, key('now'));
    expect(find.textContaining('already has a backup from'), findsOneWidget);

    await tap(tester, key('decline'));
    expect(find.byKey(const ValueKey('name_dialog_field')), findsOneWidget);
  });

  testWidgets('says what was passed over, and lists what was not copied', (
    tester,
  ) async {
    bench.backUp([docs]);
    bench.computer
      ..put('$docs/a.txt', 'a')
      ..put('$docs/big.iso', 'big')
      ..skipped['$docs/big.iso'] = ComputerBackupSkip.tooLarge
      ..skipped['$docs/node_modules'] = ComputerBackupSkip.rebuildable;
    await pump(tester);
    await tap(tester, key('now'));

    expect(
      find.text('1 folder of files that apps can make again skipped.'),
      findsOneWidget,
    );
    await tap(tester, key('show_skipped'));
    expect(find.text('big.iso'), findsOneWidget);
    expect(find.text('Too large to back up'), findsOneWidget);
  });

  testWidgets('tries the listed files again', (tester) async {
    bench.backUp([docs]);
    bench.computer
      ..put('$docs/a.txt', 'a')
      ..locked.add('$docs/a.txt');
    await pump(tester);
    await tap(tester, key('now'));
    expect(bench.quark.files, isEmpty);

    bench.computer.locked.clear();
    await tap(tester, key('show_skipped'));
    await tap(tester, key('skipped_retry'));
    expect(key('skipped_list'), findsNothing);
    expect(bench.quark.files, hasLength(1));
    expect(find.text('The 1 file in these folders is safe'), findsOneWidget);
  });

  testWidgets('says how many failed, and tries them again', (tester) async {
    bench.backUp([docs]);
    bench.computer
      ..put('$docs/a.txt', 'a')
      ..put('$docs/b.txt', 'b');
    bench.quark.damaged = 100;
    await pump(tester);
    await tap(tester, key('now'));
    expect(find.text("2 couldn't be backed up"), findsOneWidget);

    bench.quark.damaged = 0;
    await tap(
      tester,
      find.byKey(const ValueKey('backup_status_retry_this_computer')),
    );
    expect(find.text('All 2 files in these folders are safe'), findsOneWidget);
  });

  testWidgets('lists what was deleted on the Quark, and backs it up again', (
    tester,
  ) async {
    bench.backUp([docs]);
    bench.computer
      ..put('$docs/a.txt', 'a')
      ..put('$docs/b.txt', 'b')
      ..put('$docs/c.txt', 'c');
    await pump(tester);
    await tap(tester, key('now'));
    expect(key('show_deleted'), findsNothing);

    const root = 'users/ada/Computer backup/Ada-Laptop/Documents';
    bench.quark.files
      ..remove('$root/a.txt')
      ..remove('$root/b.txt');
    await tap(tester, key('now'));
    expect(
      find.text('1 file is safe · 2 deleted on your Quark'),
      findsOneWidget,
    );

    await tap(tester, key('show_deleted'));
    await tap(tester, key('skipped_retry_$docs/a.txt'));
    expect(find.text('a.txt'), findsNothing);
    expect(find.text('b.txt'), findsOneWidget);
    expect(bench.quark.files, contains('$root/a.txt'));
    await tap(tester, key('skipped_retry_$docs/b.txt'));
    expect(key('skipped_list'), findsNothing);
    expect(find.text('All 3 files in these folders are safe'), findsOneWidget);
  });

  testWidgets('never says up to date with a folder missing', (tester) async {
    bench.backUp([docs, '/home/ada/Music']);
    bench.computer
      ..put('$docs/a.txt', 'a')
      ..states['/home/ada/Music'] = ComputerFolderState.missing;
    await pump(tester);
    await tap(tester, key('now'));
    expect(find.text("1 folder couldn't be checked"), findsOneWidget);
    expect(find.textContaining('safe'), findsOneWidget); // the folder's note
  });

  testWidgets('asks before it uses a metered network', (tester) async {
    bench.backUp([docs]);
    bench.computer.put('$docs/a.txt', 'a');
    bench.conditions.set(isMetered: true);
    await pump(tester);
    await tap(tester, key('now'));
    expect(find.textContaining('may charge for what you send'), findsOneWidget);
    await tap(tester, key('decline'));
    expect(bench.quark.files, isEmpty);

    await tap(tester, key('now'));
    await tap(tester, key('accept'));
    expect(bench.quark.files, hasLength(1));
  });

  testWidgets('a missing folder says so on its row', (tester) async {
    bench.backUp([docs]);
    bench.computer.states[docs] = ComputerFolderState.missing;
    await pump(tester);
    await tap(tester, key('now'));

    expect(find.textContaining("This folder can't be found"), findsOneWidget);
  });

  for (final (platform, offers) in [
    (TargetPlatform.macOS, true),
    (TargetPlatform.linux, false),
  ]) {
    testWidgets('a folder that is shut, on ${platform.name}', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      bench
        ..backUp([docs])
        ..computer.states[docs] = ComputerFolderState.unreadable;
      await pump(tester);
      await tap(tester, key('now'));
      expect(
        find.descendant(
          of: key('folder_$docs'),
          matching: find.textContaining("isn't allowed to open"),
        ),
        findsOneWidget,
      );
      expect(
        find.text('Choose this folder again'),
        offers ? findsOneWidget : findsNothing,
      );
      if (offers) {
        bench.computer.chosen = '/home/ada/Pictures';
        await tap(tester, key('choose_again_$docs'));
        expect(find.textContaining('a different folder'), findsOneWidget);
        bench.computer.chosen = docs;
        await tap(tester, key('choose_again_$docs'));
        expect(key('choose_again_$docs'), findsNothing);
        expect(key('error'), findsNothing);
      }
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('a member has no storage device to choose', (tester) async {
    bench
      ..isAdmin = false
      ..backUp([docs]);
    await pump(tester);

    expect(key('name'), findsOneWidget);
    expect(key('device'), findsNothing);
  });

  testWidgets('goes on with the window closed once that is chosen', (
    tester,
  ) async {
    bench.backUp([docs]);
    await pump(tester);
    final toggle = find.descendant(
      of: key('keep_running'),
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect(computer.startsAtLogin, isFalse);

    await tap(tester, toggle);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(computer.startsAtLogin, isTrue);

    await tap(tester, key('quit'));
    expect(quits, 1);
    expect(computer.startsAtLogin, isTrue);

    await tap(tester, toggle);
    expect(key('quit'), findsNothing);
    expect(computer.startsAtLogin, isFalse);
  });

  testWidgets('does not offer that where the computer cannot', (tester) async {
    computer.isSupported = false;
    bench.backUp([docs]);
    await pump(tester);
    expect(key('now'), findsOneWidget);
    expect(key('keep_running'), findsNothing);
    expect(key('only_open'), findsOneWidget);
  });
}
