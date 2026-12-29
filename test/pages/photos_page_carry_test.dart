import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_photos_quark.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/pump.dart';
import '../support/test_images.dart';

/// Dragging photos from the Photos page's grid onto its albums (#5876).
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThumbnailCacheManager.instance = FakeThumbnailStore.of(testPng64);
  });
  tearDown(() {
    imageCache
      ..clear()
      ..clearLiveImages();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpPage(
    WidgetTester tester,
    FakePhotosQuark quark, {
    Size size = wideViewport,
  }) async {
    final controller = quark.controller();
    await pumpRouted(
      tester,
      size: size,
      brightness: Brightness.light,
      settle: false,
      initialLocation: AppRoutes.photos,
      routes: [
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, _) => PhotosPage(controller: controller),
        ),
      ],
    );
    await settle(tester);
  }

  Finder tile(int i) => find.byKey(ValueKey('photo_tile_sd1:camera/$i.jpg'));
  final trips = find.byKey(const ValueKey('album_tile_1'));
  Finder count(String count) =>
      find.descendant(of: trips, matching: find.text(count));

  Future<TestGesture> lift(WidgetTester tester, int photo) async {
    final mouse = await tester.startGesture(
      tester.getCenter(tile(photo)),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(0, 12));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return mouse;
  }

  testWidgets('a photo dropped on an album goes in, and Undo takes it out', (
    tester,
  ) async {
    final quark = FakePhotosQuark(isWeb: true)..countFiles = true;
    await pumpPage(tester, quark);
    expect(count('1'), findsOneWidget);

    final mouse = await lift(tester, 2);
    await mouse.moveTo(tester.getCenter(trips));
    await tester.pump();
    await mouse.up();
    await settle(tester);

    expect(quark.albumFiles[1], ['camera/1.jpg', 'camera/2.jpg']);
    expect(find.text('1 photo added to "Trips"'), findsOneWidget);
    expect(count('2'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(quark.albumFiles[1], ['camera/1.jpg']);
    expect(count('1'), findsOneWidget);
  });

  testWidgets('a drop on New album makes one, ready to be named', (
    tester,
  ) async {
    final quark = FakePhotosQuark(isWeb: true)..countFiles = true;
    await pumpPage(tester, quark, size: const Size(800, 800));
    final mouse = await lift(tester, 2);
    await mouse.moveTo(
      tester.getCenter(find.byKey(const ValueKey('album_sidebar_new_album'))),
    );
    await tester.pump();
    await mouse.up();
    await settle(tester);
    await tester.pump(const Duration(seconds: 2));

    expect(quark.albumFiles[9], ['camera/2.jpg']);
    // The hidden library waits for the name.
    final field = find.byKey(const ValueKey('album_sidebar_name'));
    expect(field, findsOneWidget);
    await tester.enterText(field, 'a/b');
    await tester.pump();
    expect(find.text("Album names can't contain a slash."), findsOneWidget);
    await tester.enterText(field, 'New album');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(field, findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 300));
    expect(trips, findsNothing);
  });

  testWidgets('dropping one already there offers no Undo', (tester) async {
    final quark = FakePhotosQuark(isWeb: true);
    await pumpPage(tester, quark);
    final mouse = await lift(tester, 1);
    await mouse.moveTo(tester.getCenter(trips));
    await tester.pump();
    await mouse.up();
    await settle(tester);
    expect(find.text('Already in "Trips"'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
    expect(quark.albumFiles[1], ['camera/1.jpg']);
  });

  testWidgets('a hidden library slides in for the drag, and leaves after', (
    tester,
  ) async {
    final quark = FakePhotosQuark(isWeb: true);
    // Too narrow for the sidebar, which is behind a button there.
    await pumpPage(tester, quark, size: const Size(800, 800));
    expect(trips, findsNothing);

    final mouse = await lift(tester, 2);
    expect(trips, findsOneWidget);
    await mouse.moveTo(tester.getCenter(trips));
    await tester.pump();
    await mouse.up();
    await settle(tester);
    expect(quark.albumFiles[1], contains('camera/2.jpg'));

    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 300));
    expect(trips, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
