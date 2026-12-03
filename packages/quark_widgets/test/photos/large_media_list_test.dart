import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The storage view's biggest items (#4189): largest first, a tap opens,
/// the circle marks, and nothing is deleted before something is marked.
void main() {
  final items = [
    LargeMediaItem(
      id: 'big',
      name: 'holiday-video-with-a-long-name-from-the-family-camera.mp4',
      sizeBytes: 3 << 30,
      modified: DateTime(2024, 3, 5),
      location: 'Camera/2024',
      isVideo: true,
    ),
    LargeMediaItem(
      id: 'small',
      name: 'beach.jpg',
      sizeBytes: 5 << 20,
      modified: DateTime(2023, 7, 1),
      location: 'USB drive · Backups',
    ),
  ];

  Future<void> pumpList(
    WidgetTester tester, {
    Size size = wideViewport,
    List<LargeMediaItem>? list,
    Set<String> selectedIds = const {},
    bool isLoading = false,
    bool more = false,
    String? error,
    List<String>? events,
  }) => pumpAt(
    tester,
    LargeMediaList(
      header: const Text('Header'),
      items: list ?? items,
      selectedIds: selectedIds,
      isLoading: isLoading,
      error: error,
      thumbnailBuilder: (context, item) => const ColoredBox(color: Colors.teal),
      onOpen: (id) => events?.add('open:$id'),
      onToggle: (id) => events?.add('toggle:$id'),
      onDeleteSelected: () => events?.add('delete'),
      onClearSelection: () => events?.add('clear'),
      onLoadMore: more ? () => events?.add('more') : null,
    ),
    size: size,
  );

  testBothViewports('lists each item with size, date and folder', (
    tester,
    size,
  ) async {
    await pumpList(tester, size: size, more: true);

    expect(find.text('Header'), findsOneWidget);
    expect(find.byKey(const ValueKey('large_media_big')), findsOneWidget);
    expect(find.textContaining('3.0 GB'), findsOneWidget);
    expect(find.text('Camera/2024'), findsOneWidget);
    expect(find.byKey(const ValueKey('large_media_load_more')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('the delete bar counts and sizes the marked items', (
    tester,
    size,
  ) async {
    await pumpList(tester, size: size, selectedIds: {'big', 'small'});

    expect(find.text('2 items · 3.0 GB'), findsOneWidget);
    expect(find.text('Delete 2 items'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no delete is offered before something is marked', (
    tester,
  ) async {
    await pumpList(tester);
    expect(find.byKey(const ValueKey('large_media_delete')), findsNothing);
  });

  testWidgets('a tap opens, the circle marks, and the bar deletes', (
    tester,
  ) async {
    final events = <String>[];
    await pumpList(tester, selectedIds: {'small'}, more: true, events: events);

    await tester.tap(find.byKey(const ValueKey('large_media_big')));
    await tester.tap(find.byKey(const ValueKey('large_media_select_small')));
    await tester.tap(find.byKey(const ValueKey('large_media_load_more')));
    await tester.tap(find.byKey(const ValueKey('large_media_clear_selection')));
    await tester.tap(find.byKey(const ValueKey('large_media_delete')));
    expect(events, ['open:big', 'toggle:small', 'more', 'clear', 'delete']);
  });

  testWidgets('shows the error instead of the items', (tester) async {
    await pumpList(tester, error: "Couldn't load your photos.");
    expect(find.byKey(const ValueKey('large_media_error')), findsOneWidget);
    expect(find.byKey(const ValueKey('large_media_big')), findsNothing);
  });

  testWidgets('shows a loader and then the empty state', (tester) async {
    await pumpList(tester, list: const [], isLoading: true);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpList(tester, list: const []);
    expect(find.byKey(const ValueKey('large_media_empty')), findsOneWidget);
  });
}
