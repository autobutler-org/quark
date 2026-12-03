import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/save_to_phone_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/services/phone_gallery.dart';
import 'package:quark/utils/error_text.dart';

/// A phone and a Quark made of fakes: what was downloaded, deleted and
/// saved, and what the Quark says about each file.
class _Fakes {
  final downloads = <String>[];
  final deleted = <String>[];
  final saves = <PhoneGallerySave>[];
  final details = <String, SaveToPhoneDetails>{};
  final hashes = <String, String>{};
  bool access = true;
  PhoneGalleryIndex index = const EmptyPhoneGalleryIndex();
  PhoneBackupLedger? ledger;
  int inFlight = 0;
  int mostInFlight = 0;
  Future<void> Function(PhoneGallerySave save)? onSave;
  Object? saveError;

  SaveToPhoneController controller(
    List<SaveToPhoneItem> items, {
    int concurrency = SaveToPhoneController.maxConcurrent,
  }) => SaveToPhoneController(
    items: () async => items,
    requestAccess: () async => access,
    openIndex: () async => index,
    openLedger: () async => ledger,
    describe: (item) async =>
        details[item.path] ??
        SaveToPhoneDetails(size: item.size, takenAt: item.takenAt),
    download: (serial, path, name) async {
      downloads.add(path);
      inFlight++;
      if (inFlight > mostInFlight) mostInFlight = inFlight;
      await Future<void>.delayed(Duration.zero);
      return PhoneGalleryFile(
        path: '/tmp/$name',
        delete: () async {
          deleted.add(path);
          inFlight--;
        },
      );
    },
    hash: (path) async => hashes[path] ?? 'unknown',
    save: (save) async {
      saves.add(save);
      await onSave?.call(save);
      final error = saveError;
      if (error != null) throw error;
      return 'asset-${saves.length}';
    },
    concurrency: concurrency,
  );
}

SaveToPhoneItem _item(String path, {int? size, DateTime? takenAt}) =>
    SaveToPhoneItem(serial: '', path: path, size: size, takenAt: takenAt);

PhoneBackupLedgerEntry _entry(String assetId, String sha, String path) =>
    PhoneBackupLedgerEntry(
      assetId: assetId,
      part: PhoneBackupFile.mainPart,
      modified: DateTime(2026),
      size: 1,
      sha256: sha,
      path: path,
    );

void main() {
  late _Fakes fakes;

  setUp(() => fakes = _Fakes());

  group('a selection', () {
    test('saves each file once and deletes every download', () async {
      final c = fakes.controller([
        _item('users/a/Photos/one.jpg'),
        _item('users/a/Photos/two.jpg'),
        _item('users/a/Photos/one.jpg'),
      ]);
      await c.start();

      expect(c.phase, SaveToPhonePhase.finished);
      expect(
        fakes.saves.map((s) => s.name),
        unorderedEquals(['one.jpg', 'two.jpg']),
      );
      expect(c.total, 2);
      expect(c.saved, 2);
      expect(fakes.deleted, unorderedEquals(fakes.downloads));
    });

    test('downloads at most two files at a time', () async {
      final c = fakes.controller([
        for (var i = 0; i < 6; i++) _item('p/$i.jpg'),
      ]);
      await c.start();

      expect(fakes.saves, hasLength(6));
      expect(fakes.mostInFlight, 2);
    });

    test('keeps the capture date the Quark read from the EXIF', () async {
      final taken = DateTime.utc(2019, 7, 4, 12);
      fakes.details['p/one.jpg'] = SaveToPhoneDetails(takenAt: taken);
      await fakes.controller([_item('p/one.jpg')]).start();

      expect(fakes.saves.single.takenAt, taken);
    });
  });

  group('a Live Photo', () {
    test('saves its still and video as one asset', () async {
      final c = fakes.controller([
        _item('b/2024/05/IMG_1.HEIC'),
        _item('b/2024/05/IMG_1.MOV'),
      ]);
      await c.start();

      expect(c.total, 1);
      final save = fakes.saves.single;
      expect(save.name, 'IMG_1.HEIC');
      expect(save.liveVideoName, 'IMG_1.MOV');
      expect(fakes.downloads, ['b/2024/05/IMG_1.HEIC', 'b/2024/05/IMG_1.MOV']);
    });

    test('takes the video the Quark names for a still alone', () async {
      fakes.details['p/IMG_2.jpg'] = const SaveToPhoneDetails(
        liveVideoPath: 'p/IMG_2.mov',
      );
      await fakes.controller([_item('p/IMG_2.jpg')]).start();

      expect(fakes.saves.single.liveVideoName, 'IMG_2.mov');
    });

    test('leaves a video with no still of its name on its own', () {
      final (:files, :videos) = SaveToPhoneController.pairLivePhotos([
        _item('p/clip.mov'),
        _item('p/IMG_3.png'),
        _item('p/IMG_3.mov'),
      ]);
      expect(files.map((f) => f.name), ['clip.mov', 'IMG_3.png', 'IMG_3.mov']);
      expect(videos, isEmpty);
    });
  });

  group('a restore', () {
    test('skips a file this phone backed up to that path', () async {
      fakes.ledger = InMemoryPhoneBackupLedger()
        ..entries[('a1', '')] = _entry(
          'a1',
          'h1',
          'users/a/Phone backup/x.jpg',
        );
      final c = fakes.controller([
        _item('users/a/Phone backup/x.jpg'),
        _item('users/a/Phone backup/y.jpg'),
      ]);
      await c.start();

      expect(c.skipped, 1);
      expect(c.saved, 1);
      expect(fakes.downloads, ['users/a/Phone backup/y.jpg']);
    });

    test('skips a file whose SHA-256 the ledger holds', () async {
      fakes.ledger = InMemoryPhoneBackupLedger()
        ..entries[('a1', '')] = _entry('a1', 'h1', '');
      fakes.hashes['/tmp/copy.jpg'] = 'h1';
      final c = fakes.controller([_item('elsewhere/copy.jpg')]);
      await c.start();

      expect(c.skipped, 1);
      expect(fakes.saves, isEmpty);
      expect(fakes.deleted, ['elsewhere/copy.jpg']);
    });

    test('saves a backed-up file the library no longer holds', () async {
      fakes.ledger = InMemoryPhoneBackupLedger()
        ..entries[('gone', '')] = _entry('gone', 'h1', 'b/x.jpg');
      fakes.index = DatedPhoneGalleryIndex(
        created: const [],
        sizeOf: (_) async => null,
      );
      final c = fakes.controller([_item('b/x.jpg')]);
      await c.start();

      expect(c.saved, 1);
    });

    test('skips a photo taken at the same moment with the same size', () async {
      final taken = DateTime.utc(2023, 1, 2, 3, 4, 5);
      // The phone's clock read two hours ahead of the UTC the Quark keeps.
      fakes.index = DatedPhoneGalleryIndex(
        created: [(id: 'p1', created: taken.add(const Duration(hours: 2)))],
        sizeOf: (id) async => 4096,
      );
      fakes.details['b/same.jpg'] = SaveToPhoneDetails(
        size: 4096,
        takenAt: taken,
      );
      fakes.details['b/bigger.jpg'] = SaveToPhoneDetails(
        size: 8192,
        takenAt: taken,
      );
      final c = fakes.controller([_item('b/same.jpg'), _item('b/bigger.jpg')]);
      await c.start();

      expect(c.skipped, 1);
      expect(fakes.downloads, ['b/bigger.jpg']);
    });

    test('cancel stops after the file being saved', () async {
      final c = fakes.controller([
        _item('b/1.jpg'),
        _item('b/2.jpg'),
        _item('b/3.jpg'),
      ], concurrency: 1);
      fakes.onSave = (_) async => c.cancel();
      await c.start();

      expect(c.phase, SaveToPhonePhase.canceled);
      expect(fakes.saves.map((s) => s.name), ['1.jpg']);
      expect(c.saved, 1);
      expect(fakes.deleted, ['b/1.jpg']);
    });

    test('lists a failure with its reason and carries on', () async {
      fakes.saveError = StateError('library refused');
      final c = fakes.controller([_item('b/1.jpg'), _item('b/raw.cr3')]);
      await c.start();

      expect(c.phase, SaveToPhonePhase.finished);
      expect(c.failures.map((f) => (f.name, f.reason)), [
        ('raw.cr3', Errors.photoLibraryRefusesKind),
        ('1.jpg', Errors.saveToPhone(StateError('library refused'))),
      ]);
      expect(fakes.deleted, ['b/1.jpg']);
    });

    test('saves nothing without permission to add', () async {
      fakes.access = false;
      final c = fakes.controller([_item('b/1.jpg')]);
      await c.start();

      expect(c.phase, SaveToPhonePhase.needsAccess);
      expect(c.error, Errors.photoLibraryAddDenied);
      expect(fakes.downloads, isEmpty);
    });

    test('fails when the files cannot be found', () async {
      final c = SaveToPhoneController(
        items: () async => throw ApiException(500, 'listing'),
        requestAccess: () async => true,
        openIndex: () async => const EmptyPhoneGalleryIndex(),
        openLedger: () async => null,
      );
      await c.start();

      expect(c.phase, SaveToPhonePhase.failed);
      expect(c.error, isNotEmpty);
    });
  });

  group('finding the files', () {
    test('a folder lists every photo and video under it', () async {
      final listed = <String>[];
      final items = await SaveToPhoneController.folderItems(
        'S1',
        'users/a/Phone backup/Pixel',
        listFiles: (path, {serials}) async {
          listed.add(path);
          expect(serials, ['S1']);
          return switch (path) {
            'users/a/Phone backup/Pixel' => [
              _node('users/a/Phone backup/Pixel/2024', isDir: true),
              _node('users/a/Phone backup/Pixel/notes.txt'),
            ],
            _ => [_node('$path/IMG_1.jpg', size: 12)],
          };
        },
      );
      expect(listed, hasLength(2));
      expect(items.single.path, 'users/a/Phone backup/Pixel/2024/IMG_1.jpg');
      expect(items.single.size, 12);
      expect(items.single.serial, 'S1');
    });

    test('an album lists its photos with their capture dates', () async {
      final taken = DateTime.utc(2020);
      final items = await SaveToPhoneController.albumItems(
        7,
        listItems: (id) async => [
          PhotoAlbumItem(
            id: 1,
            albumId: id,
            deviceSerial: 'S2',
            relPath: 'pics/a.jpg',
            addedAt: DateTime.utc(2021),
            takenAt: taken,
          ),
        ],
      );
      expect(items.single.key, ('S2', 'pics/a.jpg'));
      expect(items.single.takenAt, taken);
    });
  });

  test('a canceled-while-listing run saves nothing', () async {
    final listing = Completer<List<SaveToPhoneItem>>();
    final c = SaveToPhoneController(
      items: () => listing.future,
      requestAccess: () async => true,
      openIndex: () async => const EmptyPhoneGalleryIndex(),
      openLedger: () async => null,
      save: (_) async => fail('nothing should be saved'),
    );
    final run = c.start();
    await Future<void>.delayed(Duration.zero);
    c.cancel();
    listing.complete([_item('a.jpg')]);
    await run;

    expect(c.phase, SaveToPhonePhase.canceled);
  });
}

FileNode _node(String path, {bool isDir = false, int size = 0}) => FileNode(
  name: path.split('/').last,
  size: size,
  isDir: isDir,
  deviceName: '',
  devicePath: '',
  deviceSerial: 'S1',
  dirPath: path,
);
