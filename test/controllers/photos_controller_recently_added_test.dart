import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_photos_quark.dart';

/// Creates a fake Quark whose library is `['old.jpg', 'new.jpg']` and whose
/// last 30 days are [recent].
FakePhotosQuark _quark({List<String> recent = const ['new.jpg']}) =>
    FakePhotosQuark(
      isWeb: true,
      countDevices: false,
      libraryNames: const ['old.jpg', 'new.jpg'],
      recentPhotos: recent,
      albums: [fakePhotoAlbum(1, 'Trips', count: 1)],
    )..albumFiles = const {};

void main() {
  setUp(() {
    AppSettings.instance.photoSortField.value = PhotoSortField.added;
    AppSettings.instance.photoSortOrder.value = PhotoSortOrder.desc;
  });

  test('counts Recently added on every refresh, whatever shows', () async {
    final quark = _quark();
    final c = quark.controller();
    expect(c.recentlyAddedCount, isNull);

    await c.refresh();

    expect(c.recentlyAddedCount, 1);
    expect(c.smartAlbum, isNull);
    expect(photoNames(c), ['old.jpg', 'new.jpg']);
  });

  test('narrows the grid to the photos added recently, in its sort', () async {
    final quark = _quark();
    final c = quark.controller();
    await c.refresh();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.smartAlbum, SmartAlbum.recentlyAdded);
    expect(c.selectedAlbumId, isNull);
    expect(photoNames(c), ['new.jpg']);
    expect(c.showsCategories, isFalse);

    await c.setSort(PhotoSortField.name, PhotoSortOrder.asc);
    expect(quark.lastRecentSort, PhotoSortField.name);
  });

  test('pages Recently added as the grid scrolls', () async {
    final quark = _quark(recent: [for (var i = 0; i < 70; i++) '$i.jpg']);
    final c = quark.controller();
    await c.refresh();
    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.photoCount, PhotosController.pageSize);
    expect(c.hasMore, isTrue);
    expect(c.photoTotal, 70);

    await c.loadMoreQuarkPhotos();

    expect(c.photoCount, 70);
    expect(c.hasMore, isFalse);
    expect(quark.recentCalls, ['recent(0)', 'recent(50)']);
  });

  test('opening it ends a selection and leaves the album showing', () async {
    final c = _quark().controller();
    await c.refresh();
    await c.showAlbum(1);
    c.enterSelectionMode();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.selectedAlbumId, isNull);
    expect(c.selectionMode, isFalse);
    expect(c.albumLink, isNull);
  });

  test('an album, All photos or adding to an album leaves it', () async {
    final c = _quark().controller();
    await c.refresh();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    await c.showAlbum(1);
    expect(c.smartAlbum, isNull);
    expect(c.selectedAlbumId, 1);

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    c.showSmartAlbum(null);
    expect(c.smartAlbum, isNull);
    expect(photoNames(c), ['old.jpg', 'new.jpg']);

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    c.enterSelectionMode(addingTo: const AlbumItem(id: 1, name: 'Trips'));
    expect(c.smartAlbum, isNull);
  });

  test('the URL moving to the library leaves it showing', () async {
    final c = _quark().controller();
    await c.refresh();
    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    await c.showAlbumLink(null);

    expect(c.smartAlbum, SmartAlbum.recentlyAdded);
  });

  test('says why it could not be listed, and keeps what showed', () async {
    final quark = _quark()..recentError = const ApiException(500);
    final c = quark.controller();
    await c.refresh();
    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.recentError, isA<ApiException>());
    expect(c.recentlyAddedCount, isNull);
    expect(c.photos, isEmpty);

    quark.recentError = null;
    await c.refresh();
    expect(c.recentError, isNull);
    expect(photoNames(c), ['new.jpg']);

    quark.recentError = const ApiException(500);
    await c.refresh();
    expect(photoNames(c), ['new.jpg']);
  });
}
