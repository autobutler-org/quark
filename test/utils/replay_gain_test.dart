import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/music_gain.dart';
import 'package:quark/utils/replay_gain.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Volume leveling from ReplayGain tags (#4765).
void main() {
  const both = MusicGain(trackGainDb: -6, albumGainDb: -20);

  double volume(
    ReplayGainMode mode,
    MusicGain? gain, {
    bool playingAlbum = false,
  }) => replayGainVolume(mode: mode, gain: gain, playingAlbum: playingAlbum);

  test('off and an untagged track play at full volume', () {
    expect(volume(ReplayGainMode.off, both), 1);
    expect(volume(ReplayGainMode.track, null), 1);
    expect(volume(ReplayGainMode.album, const MusicGain(trackPeak: 1)), 1);
  });

  test('track and album modes pick their gain', () {
    expect(volume(ReplayGainMode.track, both), closeTo(0.5012, 1e-4));
    expect(volume(ReplayGainMode.album, both), closeTo(0.1, 1e-9));
  });

  test('auto uses the album gain only while an album plays through', () {
    expect(volume(ReplayGainMode.auto, both), closeTo(0.5012, 1e-4));
    expect(
      volume(ReplayGainMode.auto, both, playingAlbum: true),
      closeTo(0.1, 1e-9),
    );
  });

  test('a mode falls back to the other gain when one is missing', () {
    expect(
      volume(ReplayGainMode.album, const MusicGain(trackGainDb: -20)),
      closeTo(0.1, 1e-9),
    );
    expect(
      volume(ReplayGainMode.track, const MusicGain(albumGainDb: -20)),
      closeTo(0.1, 1e-9),
    );
  });

  test('a positive gain is clipped to full volume', () {
    expect(volume(ReplayGainMode.track, const MusicGain(trackGainDb: 6)), 1);
  });
}
