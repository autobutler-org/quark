import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_photos_quark.dart';

const _root = 'groups/everyone/Shared library';

FakePhotosQuark _quark({
  List<String> own = const ['a.jpg', 'b.jpg'],
  List<String> shared = const ['s.jpg'],
}) => FakePhotosQuark(
  isWeb: true,
  countDevices: false,
  defaultSerial: '',
  libraryDir: 'users/ann/Photos',
  libraryNames: own,
  sharedPhotos: shared,
  sharedRoot: _root,
  sharedLibrary: const SharedLibrary(path: _root, groupId: 1),
  albums: const [],
)..timelineError = const ApiException(500, 'no months');

String _own(String name) => ':users/ann/Photos/$name';
({String serial, String relPath}) _ownPath(String name) =>
    (serial: '', relPath: 'users/ann/Photos/$name');
String _shared(String name) => ':$_root/2026/08/$name';

void main() {
  setUp(() {
    AppSettings.instance.photoSortField.value = PhotoSortField.added;
    AppSettings.instance.photoSortOrder.value = PhotoSortOrder.desc;
  });

  group('the view', () {
    test('lists only the library, and All photos comes back whole', () async {
      final quark = _quark();
      final c = await quark.loaded();
      expect(c.sharedLibrary.enabled, isTrue);
      expect(photoNames(c), ['s.jpg', 'a.jpg', 'b.jpg']);

      c.showSmartAlbum(SmartAlbum.sharedLibrary);
      expect(c.photos, isEmpty, reason: 'nothing private shows as shared');
      await pumpEventQueue();

      expect(quark.askedPhotosFilters.last.shared, isTrue);
      expect(photoNames(c), ['s.jpg']);

      c.showSmartAlbum(null);
      await pumpEventQueue();

      expect(quark.askedPhotosFilters.last.shared, isFalse);
      expect(photoNames(c), ['s.jpg', 'a.jpg', 'b.jpg']);
    });

    test('never becomes the listing a cold launch shows', () async {
      final quark = _quark();
      final c = await quark.loaded();
      c.showSmartAlbum(SmartAlbum.sharedLibrary);
      await pumpEventQueue();

      expect(
        quark.listCache.photos(sort: c.sortField, order: c.sortOrder)!.total,
        3,
      );
    });

    test('searches, and counts its months, inside the library', () async {
      final quark = _quark(shared: [for (var i = 0; i < 80; i++) 's$i.jpg']);
      final c = await quark.loaded();
      c.showSmartAlbum(SmartAlbum.sharedLibrary);
      await pumpEventQueue();
      expect(c.photoTotal, 80);
      expect(quark.askedTimelineFilters.last.shared, isTrue);

      c.setSearchQuery('s7');
      await Future<void>.delayed(PhotosController.searchDebounce * 2);

      expect(quark.askedPhotosFilters.last.q, 's7');
      expect(quark.askedPhotosFilters.last.shared, isTrue);
    });

    test('opening an album or a media type leaves it', () async {
      final quark = _quark();
      final c = await quark.loaded();
      c.showSmartAlbum(SmartAlbum.sharedLibrary);
      await pumpEventQueue();

      await c.showMediaType(PhotoMediaType.videos);
      await pumpEventQueue();

      expect(c.smartAlbum, isNull);
      expect(quark.askedPhotosFilters.last.shared, isFalse);
      expect(quark.askedPhotosFilters.last.kind, PhotoMediaType.videos);
    });

    test('picking photos for an album picks from the whole library', () async {
      final quark = _quark();
      final c = await quark.loaded();
      c.showSmartAlbum(SmartAlbum.sharedLibrary);
      await pumpEventQueue();

      c.enterSelectionMode(addingTo: const AlbumItem(id: 4, name: 'Trip'));
      await pumpEventQueue();

      expect(photoNames(c), hasLength(3));
    });

    test('closes when the library is turned off', () async {
      final quark = _quark();
      final c = await quark.loaded();
      c.showSmartAlbum(SmartAlbum.sharedLibrary);
      await pumpEventQueue();

      quark.sharedLibrary = const SharedLibrary.off();
      await c.refresh();
      await pumpEventQueue();

      expect(c.smartAlbum, isNull);
      expect(c.sharedLibrary.enabled, isFalse);
      expect(quark.askedPhotosFilters.last.shared, isFalse);
      expect(photoNames(c), hasLength(3));
    });

    test('a failed check keeps what the last one said', () async {
      final quark = _quark();
      final c = await quark.loaded();

      quark.sharedLibraryError = const ApiException(500, 'down');
      await c.refresh();
      await pumpEventQueue();

      expect(c.sharedLibrary.enabled, isTrue);
    });
  });

  test('marks the library photos everywhere but in its own view', () async {
    final quark = _quark();
    final c = await quark.loaded();
    expect(
      {for (final photo in c.photos) photo.name: photo.inSharedLibrary},
      {'s.jpg': true, 'a.jpg': false, 'b.jpg': false},
    );

    c.showSmartAlbum(SmartAlbum.sharedLibrary);
    await pumpEventQueue();
    expect(c.photos.single.inSharedLibrary, isFalse);
  });

  group('moving', () {
    test('adds the selected photos that are not in it yet', () async {
      final quark = _quark();
      final c = await quark.loaded();
      c.enterSelectionMode();
      for (final id in [_own('a.jpg'), _shared('s.jpg')]) {
        c.toggleSelection(id);
      }
      expect(c.canAddSelectedToShared, isTrue);
      expect(c.canRemoveSelectedFromShared, isTrue);

      final outcome = await c.moveSelectedToShared(add: true);

      expect(outcome.done, 1);
      expect(outcome.failed, 0);
      expect(quark.sharedMoves.single.add, isTrue);
      expect(quark.sharedMoves.single.paths, ['users/ann/Photos/a.jpg']);
      expect(c.selectionMode, isFalse);
      expect(c.photos.where((p) => p.inSharedLibrary), hasLength(2));
    });

    test('takes photos back out, so they leave the view', () async {
      final quark = _quark();
      final c = await quark.loaded();
      c.showSmartAlbum(SmartAlbum.sharedLibrary);
      await pumpEventQueue();
      c.enterSelectionMode();
      c.toggleSelection(_shared('s.jpg'));
      expect(c.canAddSelectedToShared, isFalse);

      final outcome = await c.moveSelectedToShared(add: false);

      expect(outcome.done, 1);
      expect(quark.sharedMoves.single.add, isFalse);
      expect(c.photos, isEmpty);
    });

    test('sends at most 500 at a time', () async {
      final quark = _quark(own: [for (var i = 0; i < 1100; i++) 'p$i.jpg'])
        ..wholeListing = true;
      final c = await quark.loaded();
      c
        ..enterSelectionMode()
        ..selectAll();

      await c.moveSelectedToShared(add: true);

      expect(quark.sharedMoves.map((m) => m.paths.length), [500, 500, 100]);
    });

    test('keeps a skipped photo selected and says why', () async {
      final quark = _quark()
        ..sharedSkips['users/ann/Photos/b.jpg'] = 'read_only';
      final c = await quark.loaded();
      c.enterSelectionMode();
      for (final id in [_own('a.jpg'), _own('b.jpg')]) {
        c.toggleSelection(id);
      }

      final outcome = await c.moveSelectedToShared(add: true);

      expect((outcome.done, outcome.failed), (1, 1));
      expect(c.selectedIds, {_own('b.jpg')});
      expect(
        Errors.message(outcome.error, 'move it'),
        'You can only move photos you have permission to change.',
      );
    });

    test('a photo that is already there is no failure', () async {
      final quark = _quark()
        ..sharedSkips['users/ann/Photos/a.jpg'] = 'already_there';
      final c = await quark.loaded();

      await c.moveToShared(_ownPath('a.jpg'), add: true);
    });

    test('one photo throws what kept it where it was', () async {
      final quark = _quark()
        ..sharedSkips['users/ann/Photos/a.jpg'] = 'not_found';
      final c = await quark.loaded();

      await expectLater(
        c.moveToShared(_ownPath('a.jpg'), add: true),
        throwsA(isA<MessageException>()),
      );

      await c.moveToShared(_ownPath('b.jpg'), add: true);
      expect(quark.sharedPhotos, ['s.jpg', 'b.jpg']);
      expect(c.photos.where((p) => p.inSharedLibrary), hasLength(2));
    });

    test('offers nothing while the library is off', () async {
      final quark = _quark()..sharedLibrary = const SharedLibrary.off();
      final c = await quark.loaded();
      c.enterSelectionMode();
      c.toggleSelection(_own('a.jpg'));

      expect(c.canAddSelectedToShared, isFalse);
      expect(c.canRemoveSelectedFromShared, isFalse);
    });
  });
}
