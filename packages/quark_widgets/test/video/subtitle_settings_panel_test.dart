import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The subtitle panel: Off and each track, with a check on the one on, the
/// loading, error and empty states, and the size, color and background
/// choices, each calling out.
void main() {
  const tracks = [
    SubtitleTrackOption(id: 'en', label: 'English'),
    SubtitleTrackOption(
      id: 'en-forced',
      label: 'English',
      detail: 'Forced · Movie.forced.en.srt',
    ),
    SubtitleTrackOption(id: 'fr', label: 'French'),
  ];

  Future<void> pump(
    WidgetTester tester, {
    List<SubtitleTrackOption> tracks = tracks,
    String? selectedId,
    SubtitleAppearance appearance = const SubtitleAppearance(),
    ValueChanged<String?>? onTrackSelected,
    ValueChanged<SubtitleAppearance>? onAppearanceChanged,
    bool isLoading = false,
    String? error,
    Size size = wideViewport,
  }) => pumpAt(
    tester,
    SubtitleSettingsPanel(
      tracks: tracks,
      selectedId: selectedId,
      appearance: appearance,
      onTrackSelected: onTrackSelected ?? (_) {},
      onAppearanceChanged: onAppearanceChanged ?? (_) {},
      isLoading: isLoading,
      error: error,
    ),
    size: size,
  );

  bool checked(WidgetTester tester, String key) => tester
      .widget<ListTile>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(ListTile),
        ),
      )
      .selected;

  testBothViewports('lists Off then every track, and fits', (
    tester,
    size,
  ) async {
    await pump(tester, selectedId: 'fr', size: size);
    expect(find.byKey(const ValueKey('subtitle_track_off')), findsOneWidget);
    for (final t in tracks) {
      expect(find.byKey(ValueKey('subtitle_track_${t.id}')), findsOneWidget);
    }
    expect(find.text('Forced · Movie.forced.en.srt'), findsOneWidget);
    expect(checked(tester, 'subtitle_track_fr'), isTrue);
    expect(checked(tester, 'subtitle_track_off'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Off is checked when no track is on', (tester) async {
    await pump(tester);
    expect(checked(tester, 'subtitle_track_off'), isTrue);
    expect(checked(tester, 'subtitle_track_en'), isFalse);
  });

  testWidgets('picking a track or Off calls out', (tester) async {
    final picked = <String?>[];
    await pump(tester, selectedId: 'en', onTrackSelected: picked.add);
    await tester.tap(find.byKey(const ValueKey('subtitle_track_fr')));
    await tester.tap(find.byKey(const ValueKey('subtitle_track_off')));
    expect(picked, ['fr', null]);
  });

  testBothViewports('shows loading, error and empty states', (
    tester,
    size,
  ) async {
    await pump(tester, tracks: const [], isLoading: true, size: size);
    expect(
      find.byKey(const ValueKey('subtitle_tracks_loading')),
      findsOneWidget,
    );
    await pump(tester, tracks: const [], error: 'Could not list.', size: size);
    expect(find.text('Could not list.'), findsOneWidget);
    await pump(tester, tracks: const [], size: size);
    expect(find.byKey(const ValueKey('subtitle_tracks_empty')), findsOneWidget);
    // Off stays offered whatever the list's state.
    expect(find.byKey(const ValueKey('subtitle_track_off')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each appearance choice calls out with one part changed', (
    tester,
  ) async {
    final changes = <SubtitleAppearance>[];
    await pump(tester, onAppearanceChanged: changes.add);
    for (final key in [
      'subtitle_size_large',
      'subtitle_color_yellow',
      'subtitle_edge_box',
    ]) {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.tap(find.byKey(ValueKey(key)));
    }
    expect(changes, const [
      SubtitleAppearance(size: SubtitleSize.large),
      SubtitleAppearance(color: SubtitleColor.yellow),
      SubtitleAppearance(edge: SubtitleEdge.box),
    ]);
  });

  testBothViewports(
    'unavailable tracks show their explanation and cannot be picked',
    (tester, size) async {
      final picked = <String?>[];
      const unavailableReason =
          "Not available — stored as pictures and can't be shown here.";
      await pump(
        tester,
        tracks: const [
          SubtitleTrackOption(id: 'en', label: 'English', detail: 'In video'),
          SubtitleTrackOption(
            id: 'ja-pgs',
            label: 'Japanese',
            detail: 'In video',
            unavailableReason: unavailableReason,
          ),
        ],
        selectedId: 'en',
        onTrackSelected: picked.add,
        size: size,
      );
      expect(find.text('Japanese'), findsOneWidget);
      expect(find.text(unavailableReason), findsOneWidget);
      final tile = tester.widget<ListTile>(
        find.descendant(
          of: find.byKey(const ValueKey('subtitle_track_ja-pgs')),
          matching: find.byType(ListTile),
        ),
      );
      expect(tile.enabled, isFalse);
      expect(tile.selected, isFalse);
      await tester.tap(
        find.byKey(const ValueKey('subtitle_track_ja-pgs')),
        warnIfMissed: false,
      );
      expect(picked, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
