import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// A skip button of [MusicAudiobookControls]: the replay arrow with [by]'s
/// seconds over it, mirrored when it skips forward, so a skip of any length
/// draws alike.
class MusicSkipButton extends StatelessWidget {
  /// Creates the button skipping [by], back or [forward].
  const MusicSkipButton({
    required this.by,
    required this.forward,
    required this.onPressed,
    super.key,
  });

  /// How far the button skips.
  final Duration by;

  /// Whether it skips forward rather than back.
  final bool forward;

  /// Called when the button is pressed. Null disables it.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final seconds = by.inSeconds;
    return IconButton(
      tooltip: forward
          ? 'Forward $seconds seconds (→)'
          : 'Back $seconds seconds (←)',
      onPressed: onPressed,
      iconSize: 32,
      icon: Stack(
        alignment: Alignment.center,
        children: [
          Transform.flip(
            flipX: forward,
            child: const Icon(QuarkIcons.replay, size: 32),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              '$seconds',
              style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
