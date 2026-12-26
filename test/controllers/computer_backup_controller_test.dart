import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show UploadTarget;

import '../support/computer_backup_fakes.dart';

/// Backing up a computer's folders (#5574), over a computer and a Quark that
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

    test('a changed file is kept as a second copy', () async {
      bench.backUp([docs]);
      computer.put('$docs/a.txt', 'old');
      await run();
      computer.put('$docs/a.txt', 'newer', modified: 2000);
      await run();

      expect(quark.files, {
        '$root/Documents/a.txt': 'old',
        '$root/Documents/a_(1).txt': 'newer',
      });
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
      expect(computer.hashed.length, lessThan(10));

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
