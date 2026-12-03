import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// The play and sound buttons over a photo that has a short clip paired with
/// it: one plays or stops the clip, the other mutes or unmutes it.
///
/// The widget holds no state. [playing] and [muted] come in, and a tap calls
/// back out through [onPlayToggle] and [onMuteToggle]. A null [onPlayToggle]
/// disables play, for a clip that is still loading.
///
/// Its colors are fixed rather than themed, as [LiveBadge]'s are: it is drawn
/// on a photograph, so a scrim and white glyphs are what stay readable. Each
/// button answers taps across a 44 x 44 square and carries a tooltip that
/// names what a tap will do.
///
/// Key prefixes: `photo_clip_play`, `photo_clip_mute`.
///
/// ```dart
/// PhotoClipControls(
///   playing: playing,
///   muted: muted,
///   onPlayToggle: ready ? togglePlayback : null,
///   onMuteToggle: toggleMute,
/// );
/// ```
class PhotoClipControls extends StatelessWidget {
  /// Creates the controls.
  const PhotoClipControls({
    required this.playing,
    required this.muted,
    required this.onPlayToggle,
    required this.onMuteToggle,
    super.key,
  });

  /// The smallest square each button answers taps in.
  static const double minTapTarget = 44;

  /// Whether the clip is playing, which turns play into stop.
  final bool playing;

  /// Whether the clip's sound is off, which turns mute into unmute.
  final bool muted;

  /// Plays the clip, or stops it while [playing]. Null disables the button.
  final VoidCallback? onPlayToggle;

  /// Mutes the clip, or unmutes it while [muted].
  final VoidCallback onMuteToggle;

  @override
  Widget build(BuildContext context) {
    final buttons =
        <({String key, IconData icon, String label, VoidCallback? onPressed})>[
          (
            key: 'photo_clip_play',
            icon: playing ? QuarkIcons.pause : QuarkIcons.play_arrow,
            label: playing ? 'Stop clip' : 'Play clip',
            onPressed: onPlayToggle,
          ),
          (
            key: 'photo_clip_mute',
            icon: muted ? QuarkIcons.volume_off : QuarkIcons.volume_up,
            label: muted ? 'Unmute' : 'Mute',
            onPressed: onMuteToggle,
          ),
        ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(minTapTarget / 2),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final button in buttons)
            IconButton(
              key: ValueKey(button.key),
              tooltip: button.label,
              onPressed: button.onPressed,
              icon: Icon(button.icon, size: 22),
              color: Colors.white,
              disabledColor: Colors.white38,
              constraints: const BoxConstraints(
                minWidth: minTapTarget,
                minHeight: minTapTarget,
              ),
            ),
        ],
      ),
    );
  }
}
