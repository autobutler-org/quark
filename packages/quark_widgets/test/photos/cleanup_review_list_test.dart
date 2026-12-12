import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The cleanup review (#3500): a burst is one set that always keeps a frame,
/// screenshots and videos are rows, and nothing is offered for deletion
/// before something is marked.
void main() {
  const burst = CleanupBurstSet(
    id: 'b1',
    frames: [
      DuplicatePhotoItem(id: 'f1', name: 'IMG_0101.jpg', location: 'Camera'),
      DuplicatePhotoItem(id: 'f2', name: 'IMG_0102.jpg', location: 'Camera'),
    ],
  );
  final screenshot = LargeMediaItem(
    id: 's1',
    name: 'Screenshot_20260301-091500-with-a-long-name.png',
    sizeBytes: 1 << 20,
    modified: DateTime(2026, 3, 1),
    location: 'Pictures/Screenshots',
  );
  final video = LargeMediaItem(
    id: 'v1',
    name: 'birthday.mov',
    sizeBytes: 3 << 30,
    modified: DateTime(2026, 5, 4),
    location: 'Camera',
    isVideo: true,
  );

  Future<void> pumpReview(
    WidgetTester tester, {
    Size size = wideViewport,
    List<CleanupBurstSet> bursts = const [burst],
    List<LargeMediaItem>? screenshots,
    List<LargeMediaItem>? videos,
    int? screenshotTotal,
    Set<String> selectedIds = const {},
    int selectedBytes = 0,
    bool isLoading = false,
    String? error,
    List<String>? events,
  }) => pumpAt(
    tester,
    CleanupReviewList(
      bursts: bursts,
      screenshots: screenshots ?? [screenshot],
      largeVideos: videos ?? [video],
      screenshotTotal: screenshotTotal,
      selectedIds: selectedIds,
      selectedBytes: selectedBytes,
      isLoading: isLoading,
      error: error,
      thumbnailBuilder: (context, id) => const ColoredBox(color: Colors.teal),
      onOpen: (id) => events?.add('open:$id'),
      onToggle: (id) => events?.add('toggle:$id'),
      onDeleteSelected: () => events?.add('delete'),
      onClearSelection: () => events?.add('clear'),
    ),
    size: size,
  );

  testBothViewports('shows each section with its items', (tester, size) async {
    await pumpReview(tester, size: size);

    expect(find.byKey(const ValueKey('cleanup_section_bursts')), findsOne);
    expect(find.byKey(const ValueKey('cleanup_burst_b1')), findsOne);
    expect(find.text('Burst · 2 photos · keeping 2'), findsOne);
    expect(find.byKey(const ValueKey('cleanup_section_screenshots')), findsOne);
    expect(find.byKey(const ValueKey('large_media_s1')), findsOne);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('large_media_v1')),
      200,
    );
    expect(find.text('Very large videos · 1'), findsOne);
    expect(find.byKey(const ValueKey('large_media_delete')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('the delete bar counts and sizes the marked items', (
    tester,
    size,
  ) async {
    await pumpReview(
      tester,
      size: size,
      selectedIds: {'f1', 'v1'},
      selectedBytes: 3 << 30,
    );

    expect(find.text('2 items · 3.0 GB'), findsOne);
    expect(find.text('Burst · 2 photos · keeping 1'), findsOne);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a burst never gives up its last kept frame', (tester) async {
    final events = <String>[];
    await pumpReview(tester, selectedIds: {'f1'}, events: events);

    await tester.tap(find.byKey(const ValueKey('duplicate_photo_f2')));
    await tester.tap(find.byKey(const ValueKey('duplicate_photo_f1')));
    expect(events, ['toggle:f1']);
  });

  testWidgets('a row opens on tap and marks from its circle', (tester) async {
    final events = <String>[];
    await pumpReview(tester, events: events);

    await tester.tap(find.byKey(const ValueKey('large_media_s1')));
    await tester.tap(find.byKey(const ValueKey('large_media_select_s1')));
    expect(events, ['open:s1', 'toggle:s1']);
  });

  testWidgets('a section shown in part says so', (tester) async {
    await pumpReview(tester, screenshotTotal: 240);

    expect(find.text('Screenshots · 240'), findsOne);
    expect(find.textContaining('Showing the first 1.'), findsOne);
  });

  testWidgets('an empty section is left out', (tester) async {
    await pumpReview(tester, bursts: const [], videos: const []);

    expect(find.byKey(const ValueKey('cleanup_section_bursts')), findsNothing);
    expect(find.byKey(const ValueKey('cleanup_section_videos')), findsNothing);
    expect(find.byKey(const ValueKey('cleanup_section_screenshots')), findsOne);
  });

  testBothViewports('empty, loading and error each have a state', (
    tester,
    size,
  ) async {
    await pumpReview(
      tester,
      size: size,
      bursts: const [],
      screenshots: const [],
      videos: const [],
    );
    expect(find.byKey(const ValueKey('cleanup_review_empty')), findsOne);

    await pumpReview(
      tester,
      size: size,
      bursts: const [],
      screenshots: const [],
      videos: const [],
      isLoading: true,
    );
    expect(find.byType(QuarkLoader), findsOne);

    await pumpReview(tester, size: size, error: 'Couldn’t load the review.');
    expect(find.byKey(const ValueKey('cleanup_review_error')), findsOne);
    expect(tester.takeException(), isNull);
  });
}
