import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/music_repeat_mode.dart';
import '../theme/quark_tokens.dart';

/// The play queue's transport row: shuffle, previous, next and repeat.
///
/// It draws [shuffle] and [repeat] and changes neither: each press calls back,
/// and the caller decides what the queue does. A null callback disables its
/// button, such as next at the end of a queue that does not repeat. Shuffle
/// and repeat are lit in the primary color while on, and repeat shows its
/// one-track glyph for [MusicRepeatMode.one]. Each button's tooltip and
/// semantics name its state and keyboard shortcut ("Shuffle on (S)",
/// "Repeat one (R)"), so a screen reader hears what a press will change.
/// Nothing animates.
///
/// Key prefixes: `music_queue_shuffle`, `music_queue_previous`,
/// `music_queue_next` and `music_queue_repeat` on the buttons.
///
/// ```dart
/// MusicQueueControls(
///   shuffle: queue.shuffle,
///   repeat: queue.repeat,
///   onShuffle: queue.toggleShuffle,
///   onPrevious: playPrevious,
///   onNext: queue.hasNext ? playNext : null,
///   onRepeat: queue.cycleRepeat,
/// );
/// ```
class MusicQueueControls extends StatelessWidget {
  /// Creates the row for a queue in [shuffle] order repeating as [repeat].
  const MusicQueueControls({
    required this.shuffle,
    required this.repeat,
    this.onShuffle,
    this.onPrevious,
    this.onNext,
    this.onRepeat,
    super.key,
  });

  /// Whether the queue plays in shuffled order.
  final bool shuffle;

  /// What happens at the end of a track.
  final MusicRepeatMode repeat;

  /// Called to turn shuffle on or off. Null disables the button.
  final VoidCallback? onShuffle;

  /// Called to go to the previous track. Null disables the button.
  final VoidCallback? onPrevious;

  /// Called to go to the next track. Null disables the button.
  final VoidCallback? onNext;

  /// Called to move [repeat] on to its next mode. Null disables the button.
  final VoidCallback? onRepeat;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    Color? lit(bool on) => on ? tokens.primary : null;
    final repeatLabel = switch (repeat) {
      MusicRepeatMode.off => 'Repeat off (R)',
      MusicRepeatMode.all => 'Repeat all (R)',
      MusicRepeatMode.one => 'Repeat one (R)',
    };
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: tokens.spacingSm,
      children: [
        IconButton(
          key: const ValueKey('music_queue_shuffle'),
          tooltip: shuffle ? 'Shuffle on (S)' : 'Shuffle off (S)',
          isSelected: shuffle,
          color: lit(shuffle),
          icon: const Icon(QuarkIcons.shuffle),
          onPressed: onShuffle,
        ),
        IconButton(
          key: const ValueKey('music_queue_previous'),
          tooltip: 'Previous (Shift+←)',
          iconSize: 32,
          icon: const Icon(QuarkIcons.skip_previous),
          onPressed: onPrevious,
        ),
        IconButton(
          key: const ValueKey('music_queue_next'),
          tooltip: 'Next (Shift+→)',
          iconSize: 32,
          icon: const Icon(QuarkIcons.skip_next),
          onPressed: onNext,
        ),
        IconButton(
          key: const ValueKey('music_queue_repeat'),
          tooltip: repeatLabel,
          isSelected: repeat != MusicRepeatMode.off,
          color: lit(repeat != MusicRepeatMode.off),
          icon: Icon(
            repeat == MusicRepeatMode.one
                ? QuarkIcons.repeat_one
                : QuarkIcons.repeat,
          ),
          onPressed: onRepeat,
        ),
      ],
    );
  }
}
