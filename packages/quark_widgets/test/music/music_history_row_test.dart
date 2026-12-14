import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _soWhat = MusicHistoryItem(
  track: MusicTrackItem(
    path: 'Music/Kind of Blue/01 So What.flac',
    title: 'So What',
    artist: 'Miles Davis',
    album: 'Kind of Blue',
  ),
  playCount: 4,
);

const _feelingGood = MusicHistoryItem(
  track: MusicTrackItem(
    path: 'Music/Feeling Good.flac',
    serial: 'USB1',
    title: 'Feeling Good',
    album: 'I Put a Spell on You',
  ),
  playCount: 1,
);

const _longTrack = MusicHistoryItem(
  track: MusicTrackItem(
    path: 'Music/long.mp3',
    title:
        'A remarkably long track title that should truncate rather than '
        'overflow the card',
    artist: 'An artist with an equally long stage name across viewports',
  ),
  playCount: 12,
);

void main() {
  testBothViewports('renders cards without overflowing on narrow or wide', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      MusicHistoryRow(
        title: 'Most played',
        icon: QuarkIcons.play_arrow,
        keyPrefix: 'music_most',
        showPlayCount: true,
        coverBuilder: (_) =>
            (_) => const Text('cover'),
        items: const [_soWhat, _feelingGood, _longTrack],
        onTap: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Most played'), findsOneWidget);
    expect(find.text('So What'), findsOneWidget);
    expect(find.text('Miles Davis'), findsOneWidget);
    expect(find.text('4 plays'), findsOneWidget);
    // Empty artist falls back to album; singular count uses "play".
    expect(find.text('I Put a Spell on You'), findsOneWidget);
    expect(find.text('1 play'), findsOneWidget);
    expect(find.text('cover'), findsNWidgets(3));
    expect(
      tester
          .getSize(find.byKey(const ValueKey('music_most_Music/long.mp3')))
          .width,
      lessThanOrEqualTo(220),
    );
  });

  testBothViewports('takes no space when items is empty', (tester, size) async {
    await pumpAt(
      tester,
      MusicHistoryRow(
        title: 'Recently played',
        icon: QuarkIcons.history,
        keyPrefix: 'music_recent',
        items: const [],
        onTap: (_) {},
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('music_recent_section')), findsNothing);
    expect(find.text('Recently played'), findsNothing);
  });

  testWidgets('hides play count when showPlayCount is false and reports tap', (
    tester,
  ) async {
    final tapped = <MusicHistoryItem>[];
    await pumpAt(
      tester,
      MusicHistoryRow(
        title: 'Recently played',
        icon: QuarkIcons.history,
        keyPrefix: 'music_recent',
        showPlayCount: false,
        items: const [_soWhat, _feelingGood],
        onTap: tapped.add,
      ),
    );

    expect(find.text('4 plays'), findsNothing);
    expect(find.text('1 play'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('music_recent_USB1:Music/Feeling Good.flac')),
    );
    expect(tapped, [_feelingGood]);
  });

  for (final brightness in [Brightness.dark, Brightness.light]) {
    testWidgets('$brightness: text and border follow active QuarkTokens', (
      tester,
    ) async {
      await pumpAt(
        tester,
        MusicHistoryRow(
          title: 'Recently played',
          icon: QuarkIcons.history,
          keyPrefix: 'music_recent',
          items: const [_soWhat],
          onTap: (_) {},
        ),
        brightness: brightness,
      );
      final tokens = brightness == Brightness.dark
          ? QuarkTokens.dark
          : QuarkTokens.light;

      expect(
        tester.widget<Text>(find.text('Recently played')).style?.color,
        tokens.mutedForeground,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
