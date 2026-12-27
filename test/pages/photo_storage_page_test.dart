import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/photo_storage_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as api;
import 'package:quark/models/photo_storage_usage.dart';
import 'package:quark/pages/photo_storage_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/close_file.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4189: the storage view shows the totals and the biggest items, asks
/// before deleting, and only says how much moved once it has.
void main() {
  tearDown(AppSettings.instance.clearApps);

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    bool deleteFails = false,
    Object? loadError,
    VoidCallback? onLoad,
    void Function(GoRouter router, void Function(String name) delete)? onRouter,
  }) async {
    final library = <api.PhotoItem>[
      const api.PhotoItem(
        relPath: 'Camera/party.mp4',
        fileName: 'party.mp4',
        size: 3 << 30,
        mtime: 1700000000,
        serial: '',
        isVideo: true,
      ),
      const api.PhotoItem(
        relPath: 'Camera/beach.jpg',
        fileName: 'beach.jpg',
        size: 5 << 20,
        mtime: 1700000000,
        serial: '',
      ),
    ];
    final controller = PhotoStorageController(
      getUsage: () async {
        onLoad?.call();
        if (loadError != null) throw loadError;
        return const PhotoStorageUsage(
          drives: [
            DriveMediaUsage(
              serial: '',
              photoBytes: 10 << 30,
              photoCount: 4200,
              videoBytes: 30 << 30,
              videoCount: 12,
            ),
          ],
          trash: [DriveTrashUsage(serial: '', bytes: 2 << 30, count: 3)],
        );
      },
      getLargest: ({offset = 0, limit = 50}) async =>
          api.PaginatedPhotosResponse(
            photos: library.skip(offset).take(limit).toList(),
            total: library.length,
            offset: offset,
            limit: limit,
          ),
      listDevices: () async => const [],
      deleteFile: (rootDir, fileName, {deviceSerial}) async {
        if (deleteFails) throw const ApiException(500);
        library.removeWhere((p) => p.fileName == fileName);
      },
      thumbnailUrl: (path, {serial, size}) => Uri.parse('memory:$path'),
    );
    addTearDown(controller.dispose);
    setViewport(tester, size);
    final router = GoRouter(
      initialLocation: AppRoutes.photoStorage,
      routes: [
        GoRoute(
          path: AppRoutes.photoStorage,
          builder: (_, _) => PhotoStoragePage(controller: controller),
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) => Text('viewer ${state.pathParameters['path']}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    onRouter?.call(
      router,
      (name) => library.removeWhere((p) => p.fileName == name),
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();
    await tester.pump();
  }

  // #5728: closing the photo rebuilt the page with nothing marked.
  testWidgets('closing an item uncovers the same page, without what went', (
    tester,
  ) async {
    ThumbnailCacheManager.instance = FakeThumbnailStore((_) => throw 'none');
    late final GoRouter router;
    late final void Function(String name) delete;
    await pumpPage(
      tester,
      onRouter: (r, d) {
        router = r;
        delete = d;
      },
    );
    final page = tester.state(find.byType(PhotoStoragePage));
    await tester.tap(find.text('party.mp4'));
    await tester.pumpAndSettle();
    expect(
      router.state.uri.toString(),
      '/view/Camera/party.mp4?from=/photos/storage',
    );
    delete('party.mp4');

    await closeFile(tester, router);
    expect(router.state.uri.toString(), AppRoutes.photoStorage);
    expect(tester.state(find.byType(PhotoStoragePage)), same(page));
    expect(find.text('party.mp4'), findsNothing);
    expect(find.text('beach.jpg'), findsOneWidget);
  });

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('shows the totals, the trash and the biggest items at $size', (
      tester,
    ) async {
      await pumpPage(tester, size: size);

      expect(find.text('Inside your Quark'), findsOneWidget);
      expect(find.text('Videos: 30 GB · 12 videos'), findsOneWidget);
      expect(find.text('2.0 GB in the trash'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('large_media_:Camera/party.mp4')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('says how much moved to the trash once it has', (tester) async {
    await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey('large_media_select_:Camera/party.mp4')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('large_media_delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete 1 item?'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('photo_storage_delete_confirm')),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Moved 3.0 GB to the trash. Empty the trash to free the space.',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('large_media_:Camera/party.mp4')),
      findsNothing,
    );
  });

  testWidgets('a failed delete says so', (tester) async {
    await pumpPage(tester, deleteFails: true);

    await tester.tap(
      find.byKey(const ValueKey('large_media_select_:Camera/beach.jpg')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('large_media_delete')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('photo_storage_delete_confirm')),
    );
    await tester.pumpAndSettle();
    expect(find.text("Couldn't delete 1 item."), findsOneWidget);
  });

  testWidgets('a failed load is worded, not dumped', (tester) async {
    await pumpPage(tester, loadError: const ApiException(500));

    final error = tester.widget<Text>(
      find.byKey(const ValueKey('large_media_error')),
    );
    expect(error.data, isNot(contains('ApiException')));
  });

  testWidgets(
    'Open trash is hidden without files grant and reacts live (#4119)',
    (tester) async {
      AppSettings.instance.setApps([AppId.photos]);
      await pumpPage(tester);

      expect(find.byKey(const ValueKey('photo_storage_trash')), findsNothing);
      expect(
        find.byKey(const ValueKey('photo_storage_duplicates')),
        findsOneWidget,
      );

      AppSettings.instance.setApps([AppId.photos, AppId.files]);
      await tester.pump();
      expect(find.byKey(const ValueKey('photo_storage_trash')), findsOneWidget);
    },
  );

  // #5731: a phone's bar has no refresh button (#4150).
  testWidgets('pulling down the list refreshes it', (tester) async {
    var loads = 0;
    await pumpPage(tester, onLoad: () => loads++);
    expect(loads, 1);
    // A refresh within a second of the last is put off, by the real clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 1)),
    );

    await tester.fling(find.byType(LargeMediaList), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(loads, 2);
  });
}
