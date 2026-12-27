import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _photos = [
  TrashedPhotoItem(id: 'a', name: 'beach.jpg', deletedDaysAgo: 0, daysLeft: 30),
  TrashedPhotoItem(
    id: 'b',
    name: 'a-very-long-file-name-from-a-phone-backup-0001.jpg',
    deletedDaysAgo: 1,
    daysLeft: 1,
  ),
  TrashedPhotoItem(id: 'c', name: 'cake.png', deletedDaysAgo: 12),
];

void main() {
  Widget grid({
    List<TrashedPhotoItem> photos = _photos,
    bool isLoading = false,
    String? error,
    Set<String> busyIds = const {},
    List<String>? events,
    int crossAxisCount = 3,
  }) => CustomScrollView(
    slivers: [
      TrashedPhotoGrid(
        photos: photos,
        crossAxisCount: crossAxisCount,
        isLoading: isLoading,
        error: error,
        busyIds: busyIds,
        thumbnailBuilder: (context, photo) =>
            ColoredBox(color: Colors.grey, child: Text(photo.name)),
        onRestore: (id) => events?.add('restore:$id'),
        onDeleteForever: (id) => events?.add('delete:$id'),
        emptyState: const Text('Nothing deleted'),
      ),
    ],
  );

  testBothViewports('lays out every photo with its days and buttons', (
    tester,
    size,
  ) async {
    await pumpAt(tester, grid(), size: size);

    expect(tester.takeException(), isNull);
    for (final photo in _photos) {
      expect(
        find.byKey(ValueKey('trashed_photo_tile_${photo.id}')),
        findsOneWidget,
      );
    }
    expect(find.text('Deleted today'), findsOneWidget);
    expect(find.text('30 days left'), findsOneWidget);
    expect(find.text('Deleted yesterday'), findsOneWidget);
    expect(find.text('1 day left'), findsOneWidget);
    expect(find.text('Deleted 12 days ago'), findsOneWidget);
  });

  testBothViewports('drops columns rather than squeeze the buttons', (
    tester,
    size,
  ) async {
    await pumpAt(tester, grid(crossAxisCount: 8), size: size);

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byKey(const ValueKey('trashed_photo_tile_a'))).width,
      greaterThanOrEqualTo(TrashedPhotoGrid.minCellWidth),
    );
  });

  testWidgets('reports restore and delete forever with the id', (tester) async {
    final events = <String>[];
    await pumpAt(tester, grid(events: events));

    await tester.tap(find.byKey(const ValueKey('trashed_photo_restore_a')));
    await tester.tap(find.byKey(const ValueKey('trashed_photo_delete_c')));
    expect(events, ['restore:a', 'delete:c']);
  });

  testWidgets('disables a busy photo\'s buttons', (tester) async {
    final events = <String>[];
    await pumpAt(tester, grid(events: events, busyIds: const {'a'}));

    await tester.tap(find.byKey(const ValueKey('trashed_photo_restore_a')));
    await tester.tap(find.byKey(const ValueKey('trashed_photo_delete_a')));
    await tester.tap(find.byKey(const ValueKey('trashed_photo_restore_b')));
    expect(events, ['restore:b']);
  });

  testBothViewports('shows the loading, error and empty states', (
    tester,
    size,
  ) async {
    await pumpAt(tester, grid(photos: const [], isLoading: true), size: size);
    expect(
      find.byKey(const ValueKey('trashed_photo_grid_loading')),
      findsOneWidget,
    );

    await pumpAt(tester, grid(error: "Couldn't load the trash."), size: size);
    expect(find.text("Couldn't load the trash."), findsOneWidget);
    expect(find.byKey(const ValueKey('trashed_photo_tile_a')), findsNothing);

    await pumpAt(tester, grid(photos: const []), size: size);
    expect(find.text('Nothing deleted'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps the photos on screen while they reload', (tester) async {
    await pumpAt(tester, grid(isLoading: true));

    expect(find.byKey(const ValueKey('trashed_photo_tile_a')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('trashed_photo_grid_loading')),
      findsNothing,
    );
  });

  testLargeText('the days under each photo are not cut off', (
    tester,
    size,
  ) async {
    await pumpAt(tester, grid(), size: size);

    expect(tester.takeException(), isNull);
  });
}
