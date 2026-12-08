import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_collection_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/services/private_photo_purge.dart';
import 'package:quark/utils/error_text.dart';

/// #4487: the Archive and Private views list what the Quark returns, the
/// private one only after the password, and lock again.
void main() {
  wire.PhotoItem photo(String name, {String serial = ''}) => wire.PhotoItem(
    relPath: 'camera/$name',
    fileName: name,
    size: 1,
    mtime: 1700000000,
    serial: serial,
  );

  late List<wire.PhotoItem> listed;
  late bool unlocked;
  late List<PhotoMark?> asked;
  late List<({PhotoMark mark, bool marked, List<String> paths})> marks;
  late List<List<PurgedPhoto>> purges;
  late List<String> passwords;
  late int locks;
  Object? markError;
  Object? getPhotosError;
  Object? loadMoreError;
  Future<PrivateCollectionStatus> Function()? lockOverride;

  PhotoCollectionController controller(PhotoMark collection) =>
      PhotoCollectionController(
        collection: collection,
        pageSize: 2,
        getPhotos:
            ({
              int offset = 0,
              int limit = 50,
              PhotoSortField sort = PhotoSortField.added,
              PhotoSortOrder order = PhotoSortOrder.desc,
              PhotoMark? collection,
            }) async {
              asked.add(collection);
              if (offset == 0 && getPhotosError != null) {
                throw getPhotosError!;
              }
              if (offset > 0 && loadMoreError != null) {
                throw loadMoreError!;
              }
              if (collection == PhotoMark.private && !unlocked) {
                throw const ApiException(403);
              }
              return wire.PaginatedPhotosResponse(
                photos: listed.skip(offset).take(limit).toList(),
                total: listed.length,
                offset: offset,
                limit: limit,
              );
            },
        mark: (mark, {required marked, required photos}) async {
          final error = markError;
          if (error != null) throw error;
          marks.add((
            mark: mark,
            marked: marked,
            paths: [for (final p in photos) '${p.serial}:${p.relPath}'],
          ));
        },
        unlock: (password) async {
          passwords.add(password);
          if (password != 'right') throw const ApiException(403);
          unlocked = true;
          return const PrivateCollectionStatus(unlocked: true);
        },
        lock: () async {
          locks++;
          if (lockOverride != null) return lockOverride!();
          unlocked = false;
          return PrivateCollectionStatus.locked;
        },
        purge: (photos) async => purges.add(photos.toList()),
        downloadBytes: (path, {String? serial}) async =>
            Uint8List.fromList([1, 2, 3]),
        thumbnailUrl: (path, {String? serial, String? size}) =>
            Uri.parse('https://quark.local/thumb/$path'),
        mediaUrl: (path, {String? serial}) =>
            Uri.parse('https://quark.local/media/$path'),
      );

  setUp(() {
    listed = [photo('a.jpg'), photo('b.jpg', serial: 'sd1'), photo('c.jpg')];
    unlocked = false;
    asked = [];
    marks = [];
    purges = [];
    passwords = [];
    locks = 0;
    markError = null;
    getPhotosError = null;
    loadMoreError = null;
    lockOverride = null;
  });

  group('archive', () {
    test('lists exactly what the archive returns, a page at a time', () async {
      final c = controller(PhotoMark.archived);
      await c.load();

      expect(asked, [PhotoMark.archived]);
      expect(c.isLocked, isFalse);
      expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg']);
      expect(c.hasMore, isTrue);

      await c.loadMore();
      expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg', 'c.jpg']);
      expect(c.hasMore, isFalse);
      expect(
        c.thumbnailUrl(':camera/a.jpg')?.queryParameters['v'],
        '1700000000.0',
      );
    });

    test('unarchiving the selection takes the mark off and drops it', () async {
      final c = controller(PhotoMark.archived);
      await c.load();
      c.enterSelectionMode('sd1:camera/b.jpg');

      final outcome = await c.removeSelectedFromCollection();

      expect(outcome.done, 1);
      expect(marks.single.mark, PhotoMark.archived);
      expect(marks.single.marked, isFalse);
      expect(marks.single.paths, ['sd1:camera/b.jpg']);
      expect(c.photos.map((p) => p.name), ['a.jpg']);
      expect(c.total, 2);
      expect(c.selectionMode, isFalse);
      expect(purges, isEmpty);
    });

    test('moving the selection to private marks it and purges it', () async {
      final c = controller(PhotoMark.archived);
      await c.load();
      c.enterSelectionMode(':camera/a.jpg');

      await c.moveSelectedToPrivate();

      expect(marks.single.mark, PhotoMark.private);
      expect(marks.single.marked, isTrue);
      expect(purges.single.single.relPath, 'camera/a.jpg');
      expect(c.photos.map((p) => p.name), ['b.jpg']);
    });

    test('lock does nothing to the archive', () async {
      final c = controller(PhotoMark.archived);
      await c.load();
      await c.leave();

      expect(locks, 0);
      expect(c.photos, hasLength(2));
    });

    test('periodic refresh preserves loaded pages past page 1', () async {
      listed = [
        photo('a.jpg'),
        photo('b.jpg', serial: 'sd1'),
        photo('c.jpg'),
        photo('d.jpg'),
        photo('e.jpg'),
      ];
      final c = controller(PhotoMark.archived);
      await c.load();
      await c.loadMore();
      expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg', 'c.jpg', 'd.jpg']);

      await c.load();

      expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg', 'c.jpg', 'd.jpg']);
      expect(c.total, 5);
      expect(c.hasMore, isTrue);
    });

    test('loadMore failure preserves existing loaded photos', () async {
      final c = controller(PhotoMark.archived);
      await c.load();
      expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg']);

      loadMoreError = Exception('offline');
      await c.loadMore();

      expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg']);
      expect(c.error, isNull);
      expect(c.loadMoreError, isNotNull);
      expect(c.isLoadingMore, isFalse);
    });
  });

  group('private', () {
    test('a 403 reads as locked, with nothing listed and no error', () async {
      final c = controller(PhotoMark.private);
      await c.load();

      expect(asked, [PhotoMark.private]);
      expect(c.isLocked, isTrue);
      expect(c.error, isNull);
      expect(c.photos, isEmpty);
    });

    test('a wrong password stays locked and says why', () async {
      final c = controller(PhotoMark.private);
      await c.load();
      await c.unlock('wrong');

      expect(c.isLocked, isTrue);
      expect(c.unlockError, isA<ApiException>());
      expect(Errors.privateUnlock(c.unlockError), Errors.privateWrongPassword);
    });

    test('the password opens it, and lock closes it and purges what it '
        'showed', () async {
      final c = controller(PhotoMark.private);
      await c.load();
      await c.unlock('right');

      expect(passwords, ['right']);
      expect(c.isLocked, isFalse);
      expect(c.unlockError, isNull);
      expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg']);
      await c.loadMore();

      await c.lock();

      expect(locks, 1);
      expect(c.isLocked, isTrue);
      expect(c.photos, isEmpty);
      expect(purges.single.map((p) => p.relPath), [
        'camera/a.jpg',
        'camera/b.jpg',
        'camera/c.jpg',
      ]);
    });

    test('leaving locks it', () async {
      final c = controller(PhotoMark.private);
      unlocked = true;
      await c.load();

      await c.leave();

      expect(locks, 1);
      expect(unlocked, isFalse);
      expect(purges.single, hasLength(2));
    });

    test('removing from private needs no purge and drops the photo', () async {
      final c = controller(PhotoMark.private);
      unlocked = true;
      await c.load();
      c.enterSelectionMode(':camera/a.jpg');

      await c.removeSelectedFromCollection();

      expect(marks.single.mark, PhotoMark.private);
      expect(marks.single.marked, isFalse);
      expect(c.photos.map((p) => p.name), ['b.jpg']);
    });

    test('a 403 on removing (the unlock ran out) closes the view', () async {
      final c = controller(PhotoMark.private);
      unlocked = true;
      await c.load();
      c.enterSelectionMode(':camera/a.jpg');
      markError = const ApiException(403);

      final outcome = await c.removeSelectedFromCollection();

      expect(outcome.failed, 1);
      expect(
        Errors.photoMarkSelection(
          outcome.error,
          (photos) => 'take $photos out of private',
          failed: outcome.failed,
          total: outcome.total,
        ),
        Errors.privateLocked,
      );
      expect(c.isLocked, isTrue);
      expect(c.photos, isEmpty);
      expect(purges.single.map((p) => p.relPath), [
        'camera/a.jpg',
        'camera/b.jpg',
      ]);
    });

    test('load notifies listeners when a 403 locks the view', () async {
      final c = controller(PhotoMark.private);
      final states = <(bool loading, bool locked)>[];
      c.addListener(() => states.add((c.isLoading, c.isLocked)));

      await c.load();

      expect(states, [(true, false), (false, true)]);
    });

    test(
      '403 expiration during refresh and loadMore purges shown photos',
      () async {
        final c = controller(PhotoMark.private);
        unlocked = true;
        await c.load();
        expect(c.photos.map((p) => p.name), ['a.jpg', 'b.jpg']);

        unlocked = false;
        await c.load();

        expect(c.isLocked, isTrue);
        expect(c.isUnlocked, isFalse);
        expect(purges.single.map((p) => p.relPath), [
          'camera/a.jpg',
          'camera/b.jpg',
        ]);

        // Unlock again and expire on loadMore.
        await c.unlock('right');
        expect(c.isUnlocked, isTrue);
        unlocked = false;
        await c.loadMore();

        expect(c.isLocked, isTrue);
        expect(c.isUnlocked, isFalse);
        expect(purges, hasLength(2));
        expect(purges.last.map((p) => p.relPath), [
          'camera/a.jpg',
          'camera/b.jpg',
        ]);
      },
    );

    test(
      'lock purges shown photos even if remote lock hangs or throws',
      () async {
        final c = controller(PhotoMark.private);
        unlocked = true;
        await c.load();

        final neverCompletes = Completer<PrivateCollectionStatus>();
        lockOverride = () => neverCompletes.future;
        unawaited(c.lock());
        await Future<void>.delayed(Duration.zero);

        expect(c.isLocked, isTrue);
        expect(c.isUnlocked, isFalse);
        expect(purges.single.map((p) => p.relPath), [
          'camera/a.jpg',
          'camera/b.jpg',
        ]);

        // Also verify when remote lock throws.
        lockOverride = () => Future.error(Exception('network down'));
        unlocked = true;
        await c.load();
        await c.lock();

        expect(c.isLocked, isTrue);
        expect(purges, hasLength(2));
      },
    );

    test(
      'isUnlocked stays false during initial load and non-403 error',
      () async {
        final pending = Completer<wire.PaginatedPhotosResponse>();
        final c = PhotoCollectionController(
          collection: PhotoMark.private,
          getPhotos:
              ({
                int offset = 0,
                int limit = 50,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoMark? collection,
              }) => pending.future,
          purge: (_) async {},
        );
        expect(c.isUnlocked, isFalse);

        final loading = c.load();
        expect(c.isLoading, isTrue);
        expect(c.isUnlocked, isFalse);

        pending.completeError(Exception('offline'));
        await loading;
        expect(c.error, isNotNull);
        expect(c.isLocked, isFalse);
        expect(c.isUnlocked, isFalse);

        // Unlocking or a successful private listing flips isUnlocked to true.
        final c2 = controller(PhotoMark.private);
        expect(c2.isUnlocked, isFalse);
        getPhotosError = Exception('network');
        await c2.load();
        expect(c2.isUnlocked, isFalse);

        getPhotosError = null;
        unlocked = true;
        await c2.load();
        expect(c2.isUnlocked, isTrue);

        await c2.lock();
        expect(c2.isUnlocked, isFalse);
      },
    );
  });
}
