import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_cleanup_controller.dart';
import 'package:quark/models/cleanup_queue.dart';
import 'package:quark/pages/photo_cleanup_page.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #3500: the cleanup review lists a burst as one set and the screenshots
/// and large videos as rows, asks before deleting, says what a burst's kept
/// frame gains, and only says how much moved once it has.
void main() {
  Future<List<String>> pumpPage(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    VoidCallback? onLoad,
  }) async {
    final deleted = <String>[];
    final json = {
      'bursts': [
        {
          'id': ':party/b1.jpg',
          'photos': [
            {'relPath': 'party/b1.jpg', 'fileName': 'b1.jpg', 'size': 1 << 20},
            {
              'relPath': 'party/b2.jpg',
              'fileName': 'b2.jpg',
              'size': 1 << 20,
              'favorite': true,
            },
          ],
        },
      ],
      'burstTotal': 1,
      'screenshots': [
        {'relPath': 'Screenshots/s.png', 'fileName': 's.png', 'size': 1 << 20},
      ],
      'screenshotTotal': 1,
      'largeVideos': [
        {
          'relPath': 'Camera/big.mov',
          'fileName': 'big.mov',
          'size': 3 << 30,
          'isVideo': true,
        },
      ],
      'largeVideoTotal': 1,
    };
    final controller = PhotoCleanupController(
      getQueue: () async {
        onLoad?.call();
        final queue = CleanupQueue.fromJson(json);
        return CleanupQueue(
          bursts: [
            for (final burst in queue.bursts)
              burst.where((f) => !deleted.contains(f.copy.relPath)).toList(),
          ].where((b) => b.length > 1).toList(),
          screenshots: queue.screenshots,
          largeVideos: queue.largeVideos
              .where((v) => !deleted.contains(v.copy.relPath))
              .toList(),
        );
      },
      listDevices: () async => const [],
      mergeDuplicate: ({required keep, required delete}) async =>
          deleted.add(delete.relPath),
      deleteFile: (rootDir, fileName, {deviceSerial}) async =>
          deleted.add('$rootDir/$fileName'),
      thumbnailUrl: (path, {serial, size}) => Uri.parse('memory:$path'),
    );
    addTearDown(controller.dispose);
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(home: PhotoCleanupPage(controller: controller)),
    );
    await tester.pump();
    await tester.pump();
    return deleted;
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('shows the burst as one set and the rows at $size', (
      tester,
    ) async {
      await pumpPage(tester, size: size);

      expect(
        find.byKey(const ValueKey('cleanup_burst_:party/b1.jpg')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('large_media_:Screenshots/s.png')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('large_media_delete')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('deletes a frame into the kept one and reports what moved', (
    tester,
  ) async {
    final deleted = await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey('duplicate_photo_:party/b2.jpg')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('large_media_delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete 1 item?'), findsOneWidget);
    expect(find.textContaining('A favorite moves to b1.jpg.'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('photo_cleanup_delete_confirm')),
    );
    await tester.pumpAndSettle();
    expect(deleted, ['party/b2.jpg']);
    expect(
      find.text(
        'Moved 1.0 MB to the trash. Empty the trash to free the space.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('canceling deletes nothing', (tester) async {
    final deleted = await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey('large_media_select_:Screenshots/s.png')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('large_media_delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_cleanup_delete_cancel')));
    await tester.pumpAndSettle();
    expect(deleted, isEmpty);
  });

  // #5731: a phone's bar has no refresh button (#4150).
  testWidgets('pulling down the review refreshes it', (tester) async {
    var loads = 0;
    await pumpPage(tester, onLoad: () => loads++);
    expect(loads, 1);
    // A refresh within a second of the last is put off, by the real clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 1)),
    );

    await tester.fling(
      find.byType(CleanupReviewList),
      const Offset(0, 400),
      1000,
    );
    await tester.pumpAndSettle();
    expect(loads, 2);
  });
}
