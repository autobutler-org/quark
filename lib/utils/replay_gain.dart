import 'dart:math' as math;

import 'package:quark/models/music_gain.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The player volume, from 0 to 1, that levels a track with [gain] in
/// [mode] (#4765). [playingAlbum] says the track is playing as part of its
/// album, which is when [ReplayGainMode.auto] uses the album's gain.
///
/// Each mode falls back to the other gain when the file carries only one.
/// The player cannot go above full volume, so a positive gain, for a track
/// quieter than the reference, plays at full volume: leveling only ever
/// turns a track down, which is also why the peaks are not needed to avoid
/// clipping. Off, or a track with no gain at all, plays at full volume.
double replayGainVolume({
  required ReplayGainMode mode,
  required MusicGain? gain,
  bool playingAlbum = false,
}) {
  if (gain == null) return 1;
  final useAlbum = switch (mode) {
    ReplayGainMode.off => null,
    ReplayGainMode.track => false,
    ReplayGainMode.album => true,
    ReplayGainMode.auto => playingAlbum,
  };
  if (useAlbum == null) return 1;
  final db = useAlbum
      ? gain.albumGainDb ?? gain.trackGainDb
      : gain.trackGainDb ?? gain.albumGainDb;
  if (db == null) return 1;
  return math.min(1, math.pow(10, db / 20).toDouble());
}
