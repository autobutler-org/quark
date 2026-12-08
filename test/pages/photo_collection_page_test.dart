import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_collection_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/pages/photo_collection_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/private_photo_purge.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/photo_mark_copy.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_thumbnail_store.dart';

/// #4487: each view states its rules; the private one asks for the password,
/// and leaving it locks it again.
void main() {
  final png = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );
  late bool unlocked;
  late int locks;
  late int getPhotosCalls;
  late List<String> passwords;
  late List<List<PurgedPhoto>> purges;
  late List<wire.PhotoItem> listed;
  Completer<wire.PaginatedPhotosResponse>? pendingLoad;
  Object? loadError;

  PhotoCollectionController controller(PhotoMark collection) =>
      PhotoCollectionController(
        collection: collection,
        getPhotos:
            ({
              int offset = 0,
              int limit = 50,
              PhotoSortField sort = PhotoSortField.added,
              PhotoSortOrder order = PhotoSortOrder.desc,
              PhotoMark? collection,
            }) async {
              getPhotosCalls++;
              if (pendingLoad != null) return pendingLoad!.future;
              if (loadError != null) throw loadError!;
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
        unlock: (password) async {
          passwords.add(password);
          if (password != 'right') throw const ApiException(403);
          unlocked = true;
          return const PrivateCollectionStatus(unlocked: true);
        },
        lock: () async {
          locks++;
          unlocked = false;
          return PrivateCollectionStatus.locked;
        },
        purge: (photos) async => purges.add(photos.toList()),
      );

  Future<PhotoCollectionController> pump(
    WidgetTester tester,
    PhotoMark collection, {
    Size size = const Size(1280, 800),
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = controller(collection);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: PhotoCollectionPage(collection: collection, controller: c),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    return c;
  }

  setUp(() {
    ThumbnailCacheManager.instance = FakeThumbnailStore.of(png);
    unlocked = false;
    locks = 0;
    getPhotosCalls = 0;
    passwords = [];
    purges = [];
    listed = const [];
    pendingLoad = null;
    loadError = null;
    AppSettings.instance.sessionTokenNotifier.value = 'token-1';
  });

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('the archive states its rules and lists nothing yet at '
        '$size', (tester) async {
      await pump(tester, PhotoMark.archived, size: size);

      expect(find.text(PhotoMarkCopy.archiveRules), findsOneWidget);
      expect(find.text('No archived photos'), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_private_unlock')), findsNothing);
      expect(find.byKey(const ValueKey('photo_collection_lock')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the private collection asks for the password at $size', (
      tester,
    ) async {
      await pump(tester, PhotoMark.private, size: size);

      expect(find.text(PhotoMarkCopy.privateRules), findsOneWidget);
      expect(find.text('Your private photos are locked'), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_collection_lock')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a wrong password says so and stays locked', (tester) async {
    await pump(tester, PhotoMark.private);

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      'wrong',
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();

    expect(passwords, ['wrong']);
    expect(find.text(Errors.privateWrongPassword), findsOneWidget);
    expect(find.text('Your private photos are locked'), findsOneWidget);
  });

  testWidgets('the password opens it, Lock closes it, and leaving locks it', (
    tester,
  ) async {
    await pump(tester, PhotoMark.private);

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      'right',
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();

    expect(find.text('No private photos'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_collection_lock')));
    await tester.pumpAndSettle();
    expect(locks, 1);
    expect(find.text('Your private photos are locked'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      'right',
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();
    expect(unlocked, isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(locks, 2);
    expect(unlocked, isFalse);
  });

  testWidgets('Lock button is hidden before unlock is confirmed and on error', (
    tester,
  ) async {
    pendingLoad = Completer<wire.PaginatedPhotosResponse>();
    await pump(tester, PhotoMark.private, settle: false);

    expect(find.byKey(const ValueKey('photo_collection_lock')), findsNothing);

    pendingLoad!.completeError(Exception('offline'));
    pendingLoad = null;
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('photo_collection_lock')), findsNothing);
  });

  for (final state in const [
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
  ]) {
    testWidgets(
      'moving to background ($state) locks private view, pops pushed viewer, '
      'and does not refresh on resume while locked',
      (tester) async {
        listed = const [
          wire.PhotoItem(
            relPath: 'camera/secret.jpg',
            fileName: 'secret.jpg',
            size: 1,
            mtime: 1700000000,
            serial: '',
          ),
        ];
        unlocked = true;
        final c = await pump(tester, PhotoMark.private);
        expect(
          find.byKey(const ValueKey('photo_collection_lock')),
          findsOneWidget,
        );

        // Push a viewer route on top of the private collection.
        final navigator = Navigator.of(
          tester.element(find.byType(PhotoCollectionPage)),
        );
        unawaited(
          navigator.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(
                key: ValueKey('pushed_viewer'),
                body: Text('viewer'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('pushed_viewer')), findsOneWidget);

        final callsBeforePause = getPhotosCalls;
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();

        expect(c.isLocked, isTrue);
        expect(locks, 1);
        expect(purges.single.single.relPath, 'camera/secret.jpg');

        // Resuming while locked must not auto-refresh, and the popped viewer
        // must be gone.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('pushed_viewer')), findsNothing);
        expect(find.text('Your private photos are locked'), findsOneWidget);
        expect(getPhotosCalls, callsBeforePause);
      },
    );
  }

  testWidgets('session token change locks private view and pops viewer', (
    tester,
  ) async {
    listed = const [
      wire.PhotoItem(
        relPath: 'camera/secret.jpg',
        fileName: 'secret.jpg',
        size: 1,
        mtime: 1700000000,
        serial: '',
      ),
    ];
    unlocked = true;
    final c = await pump(tester, PhotoMark.private);
    final navigator = Navigator.of(
      tester.element(find.byType(PhotoCollectionPage)),
    );
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(
            key: ValueKey('pushed_viewer'),
            body: Text('viewer'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pushed_viewer')), findsOneWidget);

    AppSettings.instance.sessionTokenNotifier.value = 'token-2';
    await tester.pumpAndSettle();

    expect(c.isLocked, isTrue);
    expect(locks, 1);
    expect(purges.single.single.relPath, 'camera/secret.jpg');
    expect(find.byKey(const ValueKey('pushed_viewer')), findsNothing);

    // After dispose, session changes must not lock again.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final locksAfterDispose = locks;
    AppSettings.instance.sessionTokenNotifier.value = 'token-3';
    await tester.pump();
    expect(locks, locksAfterDispose);
  });

  testWidgets('moving to background does not lock the archive view', (
    tester,
  ) async {
    listed = const [
      wire.PhotoItem(
        relPath: 'camera/a.jpg',
        fileName: 'a.jpg',
        size: 1,
        mtime: 1700000000,
        serial: '',
      ),
    ];
    final c = await pump(tester, PhotoMark.archived);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    expect(c.isLocked, isFalse);
    expect(locks, 0);
    expect(purges, isEmpty);
    expect(c.photos, hasLength(1));
  });
}
