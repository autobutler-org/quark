import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/models/known_file.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show UploadTarget;

import '../support/computer_backup_fakes.dart';

/// Backing up a computer's folders (#5574, #5575), over a computer and a Quark that
/// live in memory.
void main() {
  const docs = '/home/ada/Documents';
  const downloads = '/home/ada/Downloads';
  const root = 'users/ada/Computer backup/Ada-Laptop';
  const usb = UploadTarget(
    serial: 'USB1',
    name: 'USB drive',
    mountPoint: '/USB1',
    isInternal: false,
  );

  late ComputerBackupBench bench;
  late FakeComputer computer;
  late FakeQuark quark;

  setUp(() {
    bench = ComputerBackupBench();
    computer = bench.computer;
    quark = bench.quark;
  });

  ComputerBackupController build({int maxFiles = 100000}) {
    final controller = bench.build(maxFiles: maxFiles);
    addTearDown(controller.dispose);
    return controller;
  }

  Future<ComputerBackupController> run() async {
    final controller = build();
    await controller.run();
    return controller;
  }

  Future<UploadTarget?> noPicker(List<UploadTarget> _, UploadTarget _, _) =>
      throw StateError('asked for a device');

  test('the desktop apps offer it', () {
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(
        ComputerBackupController.runsOnComputer(),
        const {
          TargetPlatform.linux,
          TargetPlatform.macOS,
          TargetPlatform.windows,
        }.contains(platform),
        reason: platform.name,
      );
    }
  });

  group('setting it up', () {
    test('is off on a new install, and reads nothing', () async {
      computer.put('$docs/a.txt', 'a');
      final controller = build();
      await controller.load();
      await controller.run();

      expect(controller.settings.enabled, isFalse);
      expect(controller.settings.folders, isEmpty);
      expect(computer.scans, 0);
      expect(computer.hashed, isEmpty);
      expect(quark.created, isEmpty);
    });

    test('turned on with no folder added, still reads nothing', () async {
      bench.isAdmin = false;
      final controller = build();
      await controller.load();
      await controller.setEnabled(true, pick: noPicker);
      await controller.run();

      expect(controller.settings.enabled, isTrue);
      expect(controller.settings.computerName, 'Ada-Laptop');
      expect(controller.settings.serial, '', reason: 'a member has no choice');
      expect(computer.scans, 0);
    });

    test('an admin who dismisses the device picker leaves it off', () async {
      final controller = build();
      await controller.load();
      await controller.setEnabled(true, pick: noPicker);

      expect(controller.settings.enabled, isFalse);
    });

    test(
      'adds Computer backup to the folders Photos leaves out, once',
      () async {
        bench.isAdmin = false;
        const other = PhotoFolderRule(serial: '', path: 'users/ada/Scans');
        quark.photoFolders = const PhotoFolders(folders: [other]);
        final controller = build();
        await controller.load();
        await controller.setEnabled(true, pick: noPicker);

        expect(quark.photoFolders.folders, [
          other,
          const PhotoFolderRule(serial: '', path: 'users/ada/Computer backup'),
        ]);

        // Taken out again by the person: that is not overruled.
        quark.photoFolders = const PhotoFolders(folders: [other]);
        await controller.setEnabled(false, pick: noPicker);
        await controller.setEnabled(true, pick: noPicker);
        expect(quark.photoFolders.folders, [other]);
      },
    );

    test('leaves an account that lists its only photo folders alone', () async {
      bench.isAdmin = false;
      quark.photoFolders = const PhotoFolders(mode: PhotoFolderMode.include);
      final controller = build();
      await controller.load();
      await controller.setEnabled(true, pick: noPicker);

      expect(quark.photoFoldersSaved, 0);
    });

    test('sends nothing until Photos has been told', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      quark.photoFoldersError = http.ClientException('down');
      final controller = await run();

      expect(controller.status.phase, ComputerBackupPhase.interrupted);
      expect(quark.created, isEmpty);
    });

    test('a shortcut opens the chooser at its folder and adds what was '
        'chosen', () async {
      bench.backUp([]);
      final controller = build();
      await controller.load();
      final suggested = controller.shortcuts[ComputerFolderShortcut.documents];
      computer.chosen = docs;

      expect(await controller.addFolder(startIn: suggested), isNull);

      expect(computer.chooserOpenedIn, [docs]);
      expect(bench.settings.folders.single.path, docs);
      expect(bench.settings.folders.single.confirmed, isFalse);
      expect(controller.shortcuts.keys, [ComputerFolderShortcut.downloads]);
    });

    test('says why a folder cannot be added, and adds nothing', () async {
      bench.backUp([]);
      final controller = build();
      await controller.load();
      computer
        ..chosen = '/home/ada'
        ..refusal = ComputerFolderRefusal.home;

      expect(await controller.addFolder(), ComputerFolderRefusal.home);
      expect(bench.settings.folders, isEmpty);
    });

    test('one the system shut is chosen again', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..states[docs] = ComputerFolderState.unreadable;
      final controller = await run();
      expect(controller.scanOf(docs)!.state, ComputerFolderState.unreadable);
      expect(controller.report!.foldersUnreadable, 1);

      computer.chosen = null;
      expect(await controller.chooseFolderAgain(docs), isNull);
      expect(controller.timesChosenAgain, 0);
      computer.chosen = '/home/ada/Pictures';
      expect(
        await controller.chooseFolderAgain(docs),
        ComputerFolderRefusal.notTheSame,
      );
      expect(controller.scanOf(docs), isNotNull);
      expect(bench.settings.folders.single.path, docs);

      computer
        ..chosen = docs
        ..states.clear();
      expect(await controller.chooseFolderAgain(docs), isNull);
      expect(computer.chooserOpenedIn, [docs, docs, docs]);
      expect(controller.scanOf(docs), isNull);
      expect(controller.report!.foldersUnreadable, 0);
      expect(bench.settings.folders.single.confirmed, isTrue);
      await controller.run();
      expect(quark.files.values, ['a']);
    });

    test('two folders with one name get a number, kept for good', () async {
      bench.backUp([docs]);
      final controller = build();
      await controller.load();
      computer.chosen = '/media/usb/Documents';
      await controller.addFolder();
      expect(bench.settings.folders.last.name, 'Documents_(1)');

      await controller.removeFolder(docs);
      await controller.removeFolder('/media/usb/Documents');
      await controller.addFolder();
      expect(bench.settings.folders.single.name, 'Documents_(1)');
    });
  });

  group('the first copy', () {
    test('says how much it is and waits', () async {
      bench.backUp([docs], confirmed: false);
      computer
        ..put('$docs/a.txt', 'four')
        ..put('$docs/b.txt', 'eleven char');
      final controller = await run();

      expect(controller.status.phase, ComputerBackupPhase.confirmCopy);
      expect(controller.status.estimate!.files, 2);
      expect(controller.status.estimate!.bytes, 15);
      expect(controller.status.estimate!.fits, isTrue);
      expect(quark.created, isEmpty);
      expect(computer.hashed, isEmpty);

      controller.decline();
      expect(controller.status.phase, ComputerBackupPhase.idle);
      expect(bench.settings.folders.single.confirmed, isFalse);

      await controller.run();
      await controller.confirmCopy();
      expect(controller.status.phase, ComputerBackupPhase.finished);
      expect(quark.files, hasLength(2));
    });

    test('a folder added later is asked about too', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = await run();
      computer
        ..put('$downloads/b.txt', 'b')
        ..chosen = downloads;
      await controller.addFolder();
      await controller.run();

      expect(controller.status.phase, ComputerBackupPhase.confirmCopy);
      expect(controller.status.estimate!.files, 1);
      expect(quark.files, hasLength(1));
    });

    test('lays files out as on the computer, verified and dated', () async {
      bench.backUp([docs]);
      computer.put('$docs/taxes/2025/form.pdf', 'a form', modified: 5000000);
      final controller = await run();

      const path = '$root/Documents/taxes/2025/form.pdf';
      expect(quark.files, {path: 'a form'});
      expect(quark.created.single.sha256, fakeHash('a form'));
      expect(quark.created.single.conflict, UploadConflictChoice.keepBoth);
      expect(quark.dated[path], DateTime.fromMicrosecondsSinceEpoch(5000000));
      final entry = bench.ledger.entry(docs, 'taxes/2025/form.pdf')!;
      expect(entry.quarkPath, path);
      expect(entry.dated, isTrue);
      expect(controller.status.phase, ComputerBackupPhase.finished);
      expect(controller.status.backedUp, 1);
    });

    test('sends two at a time', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 6; i++) {
        computer.put('$docs/$i.txt', 'content $i');
      }
      await run();

      expect(quark.files, hasLength(6));
      expect(quark.mostAtOnce, 2);
    });

    test('recognizes what the Quark already has, after a reinstall', () async {
      bench.backUp([docs], confirmed: false);
      computer.put('$docs/a.txt', 'same');
      quark.files['$root/Documents/a.txt'] = 'same';
      final controller = await run();
      expect(controller.status.phase, ComputerBackupPhase.nameTaken);
      expect(quark.created, isEmpty);

      await controller.useExistingFolder();
      await controller.confirmCopy();

      expect(controller.status.phase, ComputerBackupPhase.finished);
      expect(quark.files, hasLength(1));
      expect(quark.chunks, 0);
    });
  });

  group('running again', () {
    test('with no changes reads no file and sends nothing', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$docs/b.txt', 'b');
      await run();
      final asked = quark.created.length;
      computer.hashed.clear();

      final again = await run();

      expect(quark.created, hasLength(asked));
      expect(computer.hashed, isEmpty);
      expect(again.status.phase, ComputerBackupPhase.finished);
      expect(again.status.backedUp, 2);
    });

    test('a touched file is not sent, and not read a third time', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      await run();
      computer
        ..put('$docs/a.txt', 'a', modified: 2000)
        ..hashed.clear();
      await run();
      await run();

      expect(computer.hashed, ['$docs/a.txt']);
      expect(quark.created, hasLength(1));
    });

    test('a changed file replaces its copy, which becomes a version', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'old');
      await run();
      computer.put('$docs/a.txt', 'newer', modified: 2000);
      await run();

      const path = '$root/Documents/a.txt';
      expect(quark.files, {path: 'newer'});
      expect(quark.versions[path], ['old']);
      expect(quark.created.last.baseSha256, fakeHash('old'));
      expect(quark.dated[path], DateTime.fromMicrosecondsSinceEpoch(2000));
    });

    test('a file deleted on the computer stays on the Quark', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      await run();
      computer.files.clear();
      final controller = await run();

      expect(quark.files, hasLength(1));
      expect(quark.moves, isEmpty);
      expect(controller.status.phase, ComputerBackupPhase.finished);
    });

    test('a file deleted on the Quark is not sent again', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$docs/b.txt', 'b');
      await run();
      quark.files.remove('$root/Documents/a.txt');
      await run();

      expect(quark.files.keys, ['$root/Documents/b.txt']);
    });

    test('an interrupted upload carries on where it stopped', () async {
      bench.backUp([docs]);
      computer.put('$docs/big.bin', 'twelve bytes');
      quark.dropFrom = 8;
      final first = await run();
      expect(first.status.phase, ComputerBackupPhase.interrupted);
      expect(quark.chunks, 2);

      quark.dropFrom = null;
      final second = await run();

      expect(second.status.phase, ComputerBackupPhase.finished);
      expect(quark.created, hasLength(1), reason: 'the same session');
      expect(quark.chunks, 3);
      expect(quark.files.values, ['twelve bytes']);
    });

    test('a file the Quark could not date is dated later', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      quark.dateError = http.ClientException('down');
      await run();
      expect(quark.dated, isEmpty);

      quark.dateError = null;
      await run();
      expect(quark.dated, hasLength(1));
      expect(quark.created, hasLength(1));
    });
  });

  group('renamed files', () {
    Future<void> renamed(String from, String to) async {
      final file = computer.files.remove(from)!;
      computer.files[to] = file;
    }

    test('move on the Quark instead of being sent again', () async {
      bench.backUp([docs, downloads]);
      computer.put('$downloads/form.pdf', 'a form');
      await run();
      await renamed('$downloads/form.pdf', '$docs/taxes/form 2025.pdf');
      final chunks = quark.chunks;
      final controller = await run();

      expect(quark.files, {'$root/Documents/taxes/form 2025.pdf': 'a form'});
      expect(quark.chunks, chunks);
      expect(bench.ledger.entry(downloads, 'form.pdf'), isNull);
      expect(controller.status.backedUp, 1);

      await run();
      expect(quark.moves, hasLength(1));
    });

    test('are sent when more than one file has the same content', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'same')
        ..put('$docs/b.txt', 'same');
      await run();
      await renamed('$docs/a.txt', '$docs/c.txt');
      await renamed('$docs/b.txt', '$docs/d.txt');
      await run();

      expect(quark.moves, isEmpty);
      expect(quark.files, hasLength(4));
    });

    test('are sent when the copy on the Quark was edited', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'mine');
      await run();
      quark.files['$root/Documents/a.txt'] = 'edited';
      await renamed('$docs/a.txt', '$docs/b.txt');
      await run();

      expect(quark.moves, isEmpty);
      expect(quark.files, {
        '$root/Documents/a.txt': 'edited',
        '$root/Documents/b.txt': 'mine',
      });
    });

    test('never replace a file that has the new name', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'mine');
      await run();
      quark.files['$root/Documents/b.txt'] = 'someone else';
      await renamed('$docs/a.txt', '$docs/b.txt');
      await run();

      expect(quark.moves, isEmpty);
      expect(quark.files, {
        '$root/Documents/a.txt': 'mine',
        '$root/Documents/b.txt': 'someone else',
        '$root/Documents/b_(1).txt': 'mine',
      });
    });

    test('a copy of a file that is still there is sent', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'same');
      await run();
      computer.put('$docs/b.txt', 'same');
      await run();

      expect(quark.moves, isEmpty);
      expect(quark.files, hasLength(2));
    });

    for (final (what, hide) in [
      (
        'missing folder',
        () => computer.states[downloads] = ComputerFolderState.missing,
      ),
      (
        'folder that cannot be opened',
        () => computer.states[downloads] = ComputerFolderState.unreadable,
      ),
      (
        'file that cannot be opened',
        () => computer.locked.add('$downloads/a.txt'),
      ),
    ]) {
      test('a $what is not taken for files that are gone', () async {
        bench.backUp([docs, downloads]);
        computer.put('$downloads/a.txt', 'same');
        await run();
        hide();
        computer.put('$docs/a.txt', 'same');
        await run();

        expect(quark.moves, isEmpty);
        expect(quark.files, hasLength(2));
      });
    }

    test('a folder over the limit is not either', () async {
      bench.backUp([docs]);
      computer.put('$docs/z.txt', 'same');
      await run();
      computer
        ..put('$docs/a.txt', 'same')
        ..put('$docs/b.txt', 'other');
      final controller = build(maxFiles: 2);
      await controller.run();

      expect(quark.moves, isEmpty);
      expect(controller.scanOf(docs)!.leftOut, 1);
    });
  });

  group('what goes wrong', () {
    test('a missing folder does not stop the others', () async {
      bench.backUp([downloads, docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..states[downloads] = ComputerFolderState.missing;
      final controller = await run();

      expect(controller.status.phase, ComputerBackupPhase.finished);
      expect(quark.files, hasLength(1));
      expect(controller.scanOf(downloads)!.state, ComputerFolderState.missing);
    });

    test('a file that cannot be read is listed and tried again', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$docs/b.txt', 'b')
        ..beforeHash = (path) {
          if (path.endsWith('a.txt')) throw StateError('locked');
        };
      final first = await run();
      expect(first.status.phase, ComputerBackupPhase.finished);
      expect(first.status.lastRun!.notCopied, 1);
      final skipped = first.status.lastRun!.listed.single;
      expect(skipped.path, '$docs/a.txt');
      expect(skipped.reason, ComputerBackupSkip.unreadable);

      computer.beforeHash = null;
      final second = await run();
      expect(second.status.lastRun!.notCopied, 0);
      expect(quark.files, hasLength(2));
    });

    test('a file that changes while it is sent is tried next time', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'before')
        ..beforeOpen = (path) => computer.put(path, 'after!', modified: 2000);
      final first = await run();
      expect(quark.files, isEmpty);
      expect(
        first.status.lastRun!.listed.single.reason,
        ComputerBackupSkip.changed,
      );

      computer.beforeOpen = null;
      await run();
      expect(quark.files.values, ['after!']);
    });

    test('a file that arrives damaged is sent once more', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      quark.damaged = 1;
      final controller = await run();

      expect(quark.files.values, ['a']);
      expect(controller.status.lastRun!.notCopied, 0);
    });

    test('one refused file does not stop the rest', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$docs/b.txt', 'b');
      quark.refused.add('$root/Documents/a.txt');
      final controller = await run();

      expect(quark.files.values, ['b']);
      expect(
        controller.status.lastRun!.listed.single.reason,
        ComputerBackupSkip.refused,
      );
    });

    test('gives up once the Quark is out of reach', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 20; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      quark.onLanded = (_) => quark.down = http.ClientException('down');
      final controller = await run();

      expect(controller.status.phase, ComputerBackupPhase.interrupted);
      expect(quark.created.length, lessThan(10));

      quark
        ..down = null
        ..onLanded = null;
      final again = await run();
      expect(again.status.phase, ComputerBackupPhase.finished);
      expect(quark.files, hasLength(20));
    });

    test('stops before the drive is full', () async {
      bench.backUp([docs]);
      quark.devices = [FakeQuark.device(total: 1000, free: 112)];
      quark.onLanded = (_) =>
          quark.devices = [FakeQuark.device(total: 1000, free: 104)];
      computer
        ..put('$docs/a.txt', '12345678')
        ..put('$docs/b.txt', '12345679');
      final controller = await run();

      expect(controller.status.phase, ComputerBackupPhase.quarkFull);
      expect(quark.files, hasLength(1));
    });

    test('a first copy that does not fit says so', () async {
      bench.backUp([docs], confirmed: false);
      quark.devices = [FakeQuark.device(total: 1000, free: 105)];
      computer.put('$docs/a.txt', '12345678');
      final controller = await run();

      expect(controller.status.estimate!.fits, isFalse);
    });

    test('a drive that is not plugged in is said, and nothing sent', () async {
      bench.backUp([docs]);
      bench.settings = bench.settings.copyWith(serial: 'USB1');
      computer.put('$docs/a.txt', 'a');
      final controller = await run();

      expect(controller.status.phase, ComputerBackupPhase.needsDevice);
      expect(computer.scans, 0);
    });

    test('Stop ends the run, and the next one carries on', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 10; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      final controller = build();
      quark.onLanded = (_) => controller.stop();
      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.stopped);
      expect(quark.files.length, lessThan(4));

      quark.onLanded = null;
      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.finished);
      expect(quark.files, hasLength(10));
    });

    test('turning it off or removing the folder stops the sending', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 10; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      final added = bench.settings.folders;
      final controller = build();
      quark.onLanded = (_) => controller.removeFolder(docs);
      await controller.run();
      final sent = quark.files.length;
      expect(sent, lessThan(4));

      bench.settings = bench.settings.copyWith(folders: added);
      final second = build();
      quark.onLanded = (_) => second.setEnabled(false, pick: noPicker);
      await second.run();
      expect(quark.files.length, lessThan(sent + 4));
      expect(second.status.phase, ComputerBackupPhase.stopped);
    });

    test('signing out stops it, and shows nothing of the account', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 10; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      final controller = build();
      quark.onLanded = (_) => bench.account = null;
      await controller.run();
      await controller.load();

      expect(quark.files.length, lessThan(4));
      expect(controller.settings.folders, isEmpty);
      expect(controller.status.phase, ComputerBackupPhase.idle);
    });
  });

  group("the computer's folder on the Quark", () {
    test('gone altogether stops the run and asks', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      await run();
      quark.files.clear();
      final controller = await run();
      expect(controller.status.phase, ComputerBackupPhase.copyMissing);
      expect(quark.files, isEmpty);

      await controller.backUpAgain();
      expect(controller.status.phase, ComputerBackupPhase.confirmCopy);
      await controller.confirmCopy();
      expect(quark.files, hasLength(1));
    });

    test('is renamed with the computer, and nothing is sent again', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = await run();
      await controller.setComputerName('Kitchen: PC ');
      await controller.run();

      expect(quark.files.keys, [
        'users/ada/Computer backup/Kitchen_ PC/Documents/a.txt',
      ]);
      expect(quark.created, hasLength(1));
      expect(controller.status.phase, ComputerBackupPhase.finished);
    });

    test("never takes another computer's name", () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      quark.files['users/ada/Computer backup/Den/Documents/x.txt'] = 'x';
      final controller = await run();

      await expectLater(
        controller.setComputerName('Den'),
        throwsA(isA<MessageException>()),
      );
      expect(controller.settings.computerName, 'Ada-Laptop');
      expect(quark.moves, isEmpty);
    });

    test('choosing another name leaves the other computer alone', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      quark.files['$root/Documents/x.txt'] = 'x';
      final controller = await run();
      expect(controller.status.phase, ComputerBackupPhase.nameTaken);
      await controller.setComputerName('Den');
      await controller.run();

      expect(quark.moves, isEmpty);
      expect(quark.files, {
        '$root/Documents/x.txt': 'x',
        'users/ada/Computer backup/Den/Documents/a.txt': 'a',
      });
    });

    test('another drive gets everything, once the person agrees', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = await run();
      quark.devices.add(FakeQuark.device(serial: 'USB1'));
      bench.picked = usb;
      await controller.chooseDevice(pick: noPicker);
      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.confirmCopy);
      await controller.confirmCopy();

      expect(quark.files, hasLength(1));
      expect(quark.drives['USB1'], {'$root/Documents/a.txt': 'a'});
    });
  });

  group('a changed file', () {
    const copy = '$root/Documents/a.txt';
    const own = '$root/Documents/a_(1).txt';

    Future<ComputerBackupController> change(String content, int modified) {
      computer.put('$docs/a.txt', content, modified: modified);
      return run();
    }

    setUp(() => bench.backUp([docs]));

    test('that landed under a number updates that same file', () async {
      await run();
      quark.files[copy] = 'not from here';
      await change('one', 1000);
      expect(quark.files, {copy: 'not from here', own: 'one'});
      await change('two!', 2000);

      expect(quark.files, {copy: 'not from here', own: 'two!'});
      expect(quark.versions[own], ['one']);
    });

    test('leaves a copy edited on the Quark alone, then updates its '
        'own', () async {
      await change('one', 1000);
      quark.files[copy] = 'edited there';
      await change('two!', 2000);
      expect(quark.files, {copy: 'edited there', own: 'two!'});

      await change('three', 3000);
      expect(quark.files, {copy: 'edited there', own: 'three'});
      expect(quark.versions, {
        own: ['two!'],
      });
    });

    test('edited on the Quark while it is sent does the same', () async {
      await change('one', 1000);
      quark.beforeLanding = () {
        quark.beforeLanding = null;
        quark.files[copy] = 'edited there';
      };
      await change('two!', 2000);

      expect(quark.files, {copy: 'edited there', own: 'two!'});
      expect(quark.versions, isEmpty);
    });

    test('is sent though its copy was deleted on the Quark', () async {
      await change('one', 1000);
      quark.files.remove(copy);
      // Something has to be left, or the whole backup is gone.
      quark.files['$root/Documents/b.txt'] = 'b';
      await change('two!', 2000);

      expect(quark.files[copy], 'two!');
    });

    test('whose answer was lost is not sent twice', () async {
      await change('one', 1000);
      quark.files[copy] = 'two!';
      final chunks = quark.chunks;
      final controller = await change('two!', 2000);

      expect(quark.files, {copy: 'two!'});
      expect(quark.chunks, chunks);
      expect(controller.status.backedUp, 1);
    });

    test('whose old copy could not be kept is tried again, with the bytes it '
        'already sent', () async {
      await change('one', 1000);
      quark.cannotKeep = true;
      final failed = await change('longer than one chunk', 2000);
      expect(quark.files, {copy: 'one'});
      expect(
        failed.status.lastRun!.listed.single.reason,
        ComputerBackupSkip.refused,
      );
      expect(failed.status.backedUp, 0);

      quark.cannotKeep = false;
      final sessions = quark.created.length;
      final chunks = quark.chunks;
      await run();
      expect(quark.files, {copy: 'longer than one chunk'});
      expect(quark.created, hasLength(sessions));
      expect(quark.chunks, chunks + 1);
    });

    test('over the size of a version is sent once a day, and three times in '
        'all', () async {
      quark.maxVersioned = 2;
      Future<ComputerBackupController> next(String content, Duration later) {
        bench.now = bench.now.add(later);
        return change(content, bench.now.microsecondsSinceEpoch);
      }

      await change('one', 1000);
      final early = await next('two!', const Duration(hours: 23));
      expect(quark.files, hasLength(1));
      expect(early.status.lastRun!.waiting, 1);
      expect(early.status.backedUp, 0);
      expect(early.report!.filesLeft, 1);

      await next('two!', const Duration(hours: 2));
      await next('three', const Duration(days: 1, hours: 1));
      expect(quark.files.keys, [
        copy,
        '$root/Documents/a_(1).txt',
        '$root/Documents/a_(2).txt',
      ]);
      final last = await next('four!!', const Duration(days: 2));
      expect(quark.files, hasLength(3));
      final listed = last.status.lastRun!.listed.single;
      expect(listed.reason, ComputerBackupSkip.tooOften);
      expect(listed.path, '$docs/a.txt');

      // Not read again until it changes.
      computer.hashed.clear();
      await last.run();
      expect(computer.hashed, isEmpty);

      await last.retry(['$docs/a.txt']);
      expect(quark.files, hasLength(4));
      expect(last.status.lastRun!.notCopied, 0);
    });

    test('that changed too often is sent once a copy is deleted', () async {
      quark.maxVersioned = 2;
      for (final content in ['one', 'two!', 'three', 'four!!']) {
        bench.now = bench.now.add(const Duration(days: 2));
        await change(content, bench.now.microsecondsSinceEpoch);
      }
      expect(quark.files, hasLength(3));
      quark.files.remove(copy);
      await run();

      expect(quark.files.values, containsAll(['two!', 'three', 'four!!']));
    });

    test('on a USB drive is a copy of its own each time', () async {
      quark.devices.add(FakeQuark.device(serial: 'USB1'));
      bench.settings = bench.settings.copyWith(serial: 'USB1');
      for (final content in ['one', 'two!', 'three', 'four!!']) {
        bench.now = bench.now.add(const Duration(days: 2));
        await change(content, bench.now.microsecondsSinceEpoch);
      }

      expect(quark.drives['USB1'], {
        copy: 'one',
        own: 'two!',
        '$root/Documents/a_(2).txt': 'three',
      });
    });
  });

  group('a file the Quark already has somewhere else', () {
    const elsewhere = 'users/ada/Taxes/form.pdf';

    void know(String path, {bool inHome = true, String serial = ''}) =>
        quark.known
          ..clear()
          ..add(
            KnownFile(
              hash: fakeHash('a form'),
              serial: serial,
              path: path,
              inHome: inHome,
            ),
          );

    setUp(() {
      bench.backUp([docs]);
      computer.put('$docs/form.pdf', 'a form');
    });

    test('is recorded with where it is, and not sent or touched', () async {
      know(elsewhere);
      final controller = await run();

      expect(quark.files, isEmpty);
      expect(quark.dated, isEmpty);
      final entry = bench.ledger.entry(docs, 'form.pdf')!;
      expect(entry.quarkPath, elsewhere);
      expect(entry.elsewhere, isTrue);
      expect(controller.status.backedUp, 1);

      final again = await run();
      expect(again.status.phase, ComputerBackupPhase.finished);
      expect(quark.created, isEmpty);
    });

    test('is sent once that one goes away', () async {
      know(elsewhere);
      await run();
      quark.known.clear();
      await run();

      expect(quark.files, {'$root/Documents/form.pdf': 'a form'});
      expect(bench.ledger.entry(docs, 'form.pdf')!.elsewhere, isFalse);
    });

    test('is left be while the Quark cannot say', () async {
      know(elsewhere);
      await run();
      quark.knownError = const ApiException(500);
      await run();

      expect(quark.created, isEmpty);
    });

    test('is sent when it changes, leaving the other one alone', () async {
      know(elsewhere);
      quark.files[elsewhere] = 'a form';
      await run();
      computer.put('$docs/form.pdf', 'signed', modified: 2000);
      await run();

      expect(quark.files, {
        elsewhere: 'a form',
        '$root/Documents/form.pdf': 'signed',
      });
    });

    for (final (what, set) in [
      ("someone else's", () => know(elsewhere, inHome: false)),
      ('on another drive', () => know(elsewhere, serial: 'USB1')),
      (
        'another backup',
        () => know('users/ada/Computer backup/Den/Documents/form.pdf'),
      ),
    ]) {
      test('does not count when it is $what', () async {
        set();
        await run();

        expect(quark.files, hasLength(1));
      });
    }

    test('is asked about many at a time', () async {
      for (var i = 0; i < 50; i++) {
        computer.put('$docs/$i.txt', 'content $i');
      }
      await run();

      expect(quark.knownAsked.first, hasLength(51));
    });
  });

  group('by itself', () {
    ComputerBackupController app() {
      bench.now = DateTime.fromMicrosecondsSinceEpoch(
        1000,
      ).add(const Duration(days: 1));
      return build();
    }

    int ago(Duration time) => bench.now.subtract(time).microsecondsSinceEpoch;

    test('skips a folder nobody agreed to, and asks nothing', () async {
      bench.backUp([docs]);
      bench.settings = bench.settings.copyWith(
        folders: [
          ...bench.settings.folders,
          const ComputerBackupFolder(path: downloads, name: 'Downloads'),
        ],
      );
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$downloads/b.txt', 'b');
      final end = await app().runAutomatic();

      expect(end, ComputerBackupPhase.finished);
      expect(quark.files.values, ['a']);
      expect(bench.settings.folders.last.confirmed, isFalse);
    });

    test('leaves a question on the screen while it works', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = app();
      await controller.runAutomatic();
      computer
        ..put('$downloads/b.txt', 'b')
        ..chosen = downloads;
      await controller.addFolder();
      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.confirmCopy);

      computer.put('$docs/c.txt', 'c');
      await controller.runAutomatic(changed: {'$docs/c.txt'});
      expect(controller.status.phase, ComputerBackupPhase.confirmCopy);
      expect(quark.files.values, ['a', 'c']);

      await controller.confirmCopy();
      expect(quark.files, hasLength(3));
    });

    test('sends a file only once it has been left alone', () async {
      bench.backUp([docs]);
      final controller = app();
      computer
        ..put('$docs/a.txt', 'a', modified: ago(const Duration(seconds: 10)))
        ..put('$docs/b.txt', 'b', modified: ago(const Duration(seconds: 31)));
      await controller.runAutomatic();

      expect(quark.files.values, ['b']);
      expect(controller.waiting, {
        '$docs/a.txt': bench.now.add(const Duration(seconds: 20)),
      });
      expect(controller.status.backedUp, 1);
      expect(controller.status.total, 2);

      bench.now = bench.now.add(const Duration(seconds: 21));
      await controller.runAutomatic(changed: {'$docs/a.txt'});
      expect(quark.files.values, ['b', 'a']);
      expect(controller.waiting, isEmpty);
      expect(computer.scans, 1);
    });

    test('sends one file at most every ten minutes, or when asked', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'one');
      final controller = app();
      await controller.runAutomatic();
      bench.now = bench.now.add(const Duration(minutes: 5));
      computer.put(
        '$docs/a.txt',
        'two!',
        modified: ago(const Duration(minutes: 1)),
      );
      await controller.runAutomatic();
      expect(quark.files.values, ['one']);
      expect(
        controller.waiting.values.single,
        bench.now.add(const Duration(minutes: 5)),
      );

      await controller.run();
      expect(quark.files.values, ['two!']);
      expect(controller.waiting, isEmpty);
    });

    test('a changed file is found without reading every folder', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 20; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      final controller = app();
      await controller.runAutomatic();
      computer.put('$docs/3.txt', 'new');
      computer.files.remove('$docs/4.txt');
      computer.hashed.clear();
      await controller.runAutomatic(changed: {'$docs/3.txt', '$docs/4.txt'});

      expect(computer.scans, 1);
      expect(computer.looks, [
        {
          docs: {'3.txt', '4.txt'},
        },
      ]);
      expect(controller.status.total, 19);
      expect(controller.status.backedUp, 18, reason: 'sent moments ago');
      bench.now = bench.now.add(const Duration(minutes: 11));
      await controller.runAutomatic(changed: {'$docs/3.txt'});
      expect(controller.status.backedUp, 19);
      expect(quark.files['$root/Documents/3.txt'], 'new');
    });

    test('a renamed folder is moved, not sent', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/old/a.txt', 'a')
        ..put('$docs/old/b.txt', 'b!');
      final controller = app();
      await controller.runAutomatic();
      final chunks = quark.chunks;
      computer.files
        ..['$docs/new/a.txt'] = computer.files.remove('$docs/old/a.txt')!
        ..['$docs/new/b.txt'] = computer.files.remove('$docs/old/b.txt')!;
      await controller.runAutomatic(changed: {'$docs/old', '$docs/new'});

      expect(quark.files.keys, [
        '$root/Documents/new/a.txt',
        '$root/Documents/new/b.txt',
      ]);
      expect(quark.chunks, chunks);
      expect(controller.status.total, 2);
      expect(controller.status.backedUp, 2);
    });

    test('a drive unplugged halfway takes nothing off the count', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = app();
      await controller.runAutomatic();
      computer.states[docs] = ComputerFolderState.missing;
      await controller.runAutomatic(changed: {docs});

      expect(controller.scanOf(docs)!.state, ComputerFolderState.missing);
      expect(controller.status.total, 1);
      expect(quark.moves, isEmpty);
    });

    test('waits on a metered network, where asking goes ahead', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      bench.conditions.set(isMetered: true);
      final controller = app();
      expect(
        await controller.runAutomatic(),
        ComputerBackupPhase.waitingForNetwork,
      );
      expect(quark.files, isEmpty);

      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.confirmMetered);
      expect(quark.files, isEmpty);
      await controller.confirmMetered();
      expect(quark.files, hasLength(1));

      // Agreed to once, not from then on.
      computer.put('$docs/b.txt', 'b');
      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.confirmMetered);
      controller.decline();
      expect(quark.files, hasLength(1));
    });

    test('stops when the network becomes metered, also when asked', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 10; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      quark.onLanded = (_) => bench.conditions.set(isMetered: true);
      final controller = app();
      expect(
        await controller.runAutomatic(),
        ComputerBackupPhase.waitingForNetwork,
      );
      final sent = quark.files.length;
      expect(sent, lessThan(4));

      bench.conditions.set(isMetered: false);
      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.confirmMetered);
      expect(quark.files.length, lessThan(sent + 4));
    });

    test('waits on a low battery, where asking goes ahead', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      bench.conditions.set(isSavingPower: true);
      final controller = app();
      expect(
        await controller.runAutomatic(),
        ComputerBackupPhase.waitingForPower,
      );
      await controller.run();
      expect(quark.files, hasLength(1));
    });

    test('waits while the Quark is out of reach', () async {
      bench
        ..backUp([docs])
        ..isOffline = true;
      computer.put('$docs/a.txt', 'a');

      expect(await app().runAutomatic(), ComputerBackupPhase.interrupted);
      expect(computer.scans, 0);
    });

    test('does not go on after the person chose Stop', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 10; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      final controller = app();
      quark.onLanded = (_) => controller.stop();
      await controller.runAutomatic();
      quark.onLanded = null;
      final sent = quark.files.length;
      expect(await controller.runAutomatic(), ComputerBackupPhase.stopped);
      expect(quark.files, hasLength(sent));

      await controller.run();
      expect(quark.files, hasLength(10));
      computer.put('$docs/more.txt', 'more');
      await controller.runAutomatic();
      expect(quark.files, hasLength(11));
    });

    test('is finished first when the person chooses Back up now', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = app();
      final automatic = controller.runAutomatic();
      final asked = controller.run();
      await automatic;
      await asked;

      expect(computer.scans, 2);
      expect(controller.status.phase, ComputerBackupPhase.finished);
    });

    test('nothing is running while the computer is renamed', () async {
      bench.backUp([docs]);
      for (var i = 0; i < 10; i++) {
        computer.put('$docs/$i.txt', '$i');
      }
      final controller = app();
      await controller.runAutomatic();
      computer.put('$docs/more.txt', 'more');
      final automatic = controller.runAutomatic();
      await controller.setComputerName('Kitchen');
      await automatic;

      expect(
        quark.files.keys.where((path) => !path.contains('/Kitchen/')),
        isEmpty,
      );
    });
  });

  group('telling the Quark (#5579)', () {
    late ComputerBackupReport last;

    /// Waits for what the Quark is told, which no run waits for.
    Future<void> settle() async {
      await pumpEventQueue();
      last = bench.reports.last;
    }

    test('how many files are safe, once a run is over', () async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$docs/b.txt', 'b')
        ..put('$docs/big.iso', 'big')
        ..put('$docs/cloud.txt', 'c')
        ..skipped['$docs/big.iso'] = ComputerBackupSkip.tooLarge
        ..skipped['$docs/cloud.txt'] = ComputerBackupSkip.cloudOnly;
      final controller = await run();
      await settle();

      expect(last.toJson(), {
        'name': 'Ada-Laptop',
        'backupEnabled': true,
        'targetSerial': '',
        'filesBackedUp': 2,
        'filesLeft': 0,
        'filesFailed': 0,
        'filesDeletedOnQuark': 0,
        'skipped': {'cloudOnly': 1, 'tooLarge': 1},
        'folders': 1,
        'foldersMissing': 0,
        'foldersUnreadable': 0,
        'lastFinishedAt': bench.now.toUtc().toIso8601String(),
      });
      expect(controller.report, last);
    });

    test('that nothing is finished while a folder waits for a yes', () async {
      bench.backUp([docs], confirmed: false);
      computer.put('$docs/a.txt', 'a');
      final controller = await run();
      await settle();
      expect(last.filesLeft, 1);
      expect(last.lastFinishedAt, isNull);

      await controller.confirmCopy();
      await settle();
      expect(last.filesLeft, 0);
      expect(last.lastFinishedAt, isNotNull);
    });

    test('what failed, apart from what is left', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      quark.damaged = 100;
      final controller = await run();
      await settle();
      expect((last.filesFailed, last.filesLeft), (1, 0));

      // A computer started again knows it from its record.
      final again = bench.build();
      addTearDown(again.dispose);
      await again.load();
      expect(again.hasLooked, isFalse);
      expect(again.report!.filesFailed, 1);

      quark.damaged = 0;
      await controller.retry(['$docs/a.txt']);
      await settle();
      expect((last.filesFailed, last.filesBackedUp), (0, 1));
    });

    test('which folders could not be looked into', () async {
      bench.backUp([docs, downloads]);
      computer
        ..states[docs] = ComputerFolderState.missing
        ..states[downloads] = ComputerFolderState.unreadable;
      await run();
      await settle();
      expect((last.foldersMissing, last.foldersUnreadable), (1, 1));
    });

    test('the same news at most once an hour', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = await run();
      await settle();
      final told = bench.reports.length;
      bench.now = bench.now.add(const Duration(minutes: 59));
      await controller.run();
      await pumpEventQueue();
      expect(bench.reports, hasLength(told));
      bench.now = bench.now.add(const Duration(minutes: 1));
      await controller.run();
      await pumpEventQueue();
      expect(bench.reports, hasLength(told + 1));
    });

    test('again after it was not heard', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      bench.reportError = Exception('no route');
      final controller = await run();
      expect(controller.status.phase, ComputerBackupPhase.finished);
      await pumpEventQueue();
      bench.reportError = null;
      await controller.run();
      await pumpEventQueue();
      expect(bench.reports, hasLength(1));
    });

    test('nothing over a network nobody agreed to use', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      bench.conditions.set(isMetered: true);
      await run();
      await pumpEventQueue();
      expect(bench.reports, isEmpty);
    });

    test('when it is turned off, renamed or a folder is removed', () async {
      bench.backUp([docs, downloads]);
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$downloads/b.txt', 'b');
      final controller = await run();
      await controller.removeFolder(downloads);
      await settle();
      expect((last.folders, last.filesBackedUp), (1, 1));
      await controller.setComputerName('Kitchen');
      await settle();
      expect(last.name, 'Kitchen');
      await controller.setEnabled(false, pick: (_, _, _) async => null);
      await settle();
      expect(last.backupEnabled, isFalse);
    });

    test('that nothing is safe on a drive that was just chosen', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'a');
      final controller = await run();
      bench.picked = const UploadTarget(
        serial: 'usb',
        name: 'USB',
        mountPoint: '/usb',
        isInternal: false,
      );
      await controller.chooseDevice(pick: (_, _, _) async => bench.picked);
      expect(controller.report!.filesBackedUp, 0);
      expect(controller.report!.filesLeft, 1);
      expect(controller.report!.lastFinishedAt, isNull);
    });
  });

  group('what was deleted on the Quark (#5579)', () {
    const copy = '$root/Documents/a.txt';
    late ComputerBackupController controller;

    setUp(() async {
      bench.backUp([docs]);
      computer
        ..put('$docs/a.txt', 'a')
        ..put('$docs/b.txt', 'b');
      controller = await run();
      quark.files.remove(copy);
    });

    test('is listed, and not counted as safe', () async {
      await controller.run();
      expect(controller.deletedOnQuark, {'$docs/a.txt'});
      expect(controller.report!.filesDeletedOnQuark, 1);
      expect(controller.report!.filesBackedUp, 1);
      expect(controller.status.backedUp, 1);
      expect(quark.files, isNot(contains(copy)));

      final again = bench.build();
      addTearDown(again.dispose);
      await again.load();
      expect(again.report!.filesDeletedOnQuark, 1);
    });

    test('is sent again when the person asks', () async {
      await controller.run();
      await controller.backUpDeleted(['$docs/a.txt']);
      expect(quark.files, contains(copy));
      expect(controller.deletedOnQuark, isEmpty);
      expect(controller.report!.filesBackedUp, 2);

      final again = bench.build();
      addTearDown(again.dispose);
      await again.run();
      expect(again.deletedOnQuark, isEmpty);
    });

    test('does not count a file that was moved or changed there', () async {
      quark.known.add(
        KnownFile(
          hash: fakeHash('a'),
          path: 'users/ada/Kept/a.txt',
          serial: '',
          inHome: true,
        ),
      );
      quark.files['$root/Documents/b.txt'] = 'edited there';
      await controller.run();
      expect(controller.deletedOnQuark, isEmpty);
    });

    test('is looked for every few hours, and stays known between', () async {
      await controller.run();
      quark.files.remove('$root/Documents/b.txt');
      quark.files['$root/other.txt'] = 'x';
      await controller.runAutomatic();
      expect(controller.deletedOnQuark, {'$docs/a.txt'});
      bench.now = bench.now.add(ComputerBackupConfig.scanInterval);
      await controller.runAutomatic();
      expect(controller.deletedOnQuark, {'$docs/a.txt', '$docs/b.txt'});
    });

    test('keeps what it knew when the Quark cannot say', () async {
      await controller.run();
      quark.knownError = Exception('no route');
      await controller.run();
      expect(controller.deletedOnQuark, {'$docs/a.txt'});
    });

    test('is everything when the whole folder is gone', () async {
      quark.files.clear();
      await controller.run();
      expect(controller.status.phase, ComputerBackupPhase.copyMissing);
      expect(controller.report!.filesBackedUp, 0);
      expect(controller.report!.filesDeletedOnQuark, 2);
    });
  });

  test('changes nothing on the computer', () async {
    bench.backUp([docs, downloads]);
    computer
      ..put('$docs/a.txt', 'a')
      ..put('$downloads/b.txt', 'b');
    final before = Map.of(computer.files);
    await run();
    await run();

    expect(computer.files, before);
  });
}
