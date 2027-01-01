import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_app_bar.dart';
import '../theme/quark_tokens.dart';

/// The music player's mute button and, on a computer, its volume slider
/// (#6087).
///
/// It draws [volume] and [muted] and changes neither: the mute button calls
/// [onToggleMute] and the slider calls [onVolumeChanged] with the level
/// picked, 0 to 1 in steps of 10%, and the caller decides what the player
/// does. While muted the slider shows 0, whatever level the caller keeps.
///
/// The slider shows only on a computer: a macOS, Windows or Linux platform
/// (the desktop apps, and a browser on a computer) in a window at least
/// [QuarkAppBar.compactBreakpoint] wide. A phone or tablet, and a narrow
/// window, get the mute button alone; a phone's own volume buttons set its
/// volume. The tooltips name the keyboard shortcuts: "Mute (M)" and
/// "Volume (↑ ↓)". Nothing animates.
///
/// Key prefixes: `music_volume_mute` on the mute button and
/// `music_volume_slider` on the slider.
///
/// ```dart
/// MusicVolumeControl(
///   volume: player.volume,
///   muted: player.muted,
///   onToggleMute: player.toggleMute,
///   onVolumeChanged: player.setVolume,
/// );
/// ```
class MusicVolumeControl extends StatelessWidget {
  /// Creates the control for a player at [volume], [muted] or not.
  const MusicVolumeControl({
    required this.volume,
    required this.muted,
    required this.onToggleMute,
    required this.onVolumeChanged,
    super.key,
  });

  /// The volume level, 0 to 1.
  final double volume;

  /// Whether the player is muted.
  final bool muted;

  /// Called when the mute button is pressed.
  final VoidCallback onToggleMute;

  /// Called with the level, 0 to 1, as the slider is dragged or stepped.
  final ValueChanged<double> onVolumeChanged;

  /// How wide the slider is.
  static const double sliderWidth = 160;

  /// Whether the slider shows in [context]: on a computer platform in a
  /// window that is not phone-narrow.
  static bool showsSlider(BuildContext context) {
    final computer = switch (Theme.of(context).platform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };
    return computer && !QuarkAppBar.isCompact(context);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final shown = muted ? 0.0 : volume.clamp(0.0, 1.0);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const ValueKey('music_volume_mute'),
          tooltip: muted ? 'Unmute (M)' : 'Mute (M)',
          icon: Icon(muted ? QuarkIcons.volume_off : QuarkIcons.volume_up),
          onPressed: onToggleMute,
        ),
        if (showsSlider(context))
          SizedBox(
            width: sliderWidth,
            child: Tooltip(
              message: 'Volume (↑ ↓)',
              child: Slider(
                key: const ValueKey('music_volume_slider'),
                value: shown,
                divisions: 10,
                activeColor: tokens.primary,
                semanticFormatterCallback: (v) =>
                    'Volume ${(v * 100).round()}%',
                onChanged: onVolumeChanged,
              ),
            ),
          ),
      ],
    );
  }
}
