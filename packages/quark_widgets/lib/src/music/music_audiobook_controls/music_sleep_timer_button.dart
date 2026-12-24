import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/show_quark_menu.dart';
import '../../models/quark_menu_entry.dart';
import '../../photos/video_badge.dart';

/// The sleep timer button of [MusicAudiobookControls]: the moon, with the
/// time left beside it while the timer runs. Pressing it opens a menu of
/// [after]'s lengths, the end of the chapter when [onSleepAtChapterEnd] is
/// set, and turning the timer off while it runs.
///
/// Key prefixes: `music_sleep_<minutes>` on each length's row,
/// `music_sleep_chapter_end` and `music_sleep_off`.
class MusicSleepTimerButton extends StatelessWidget {
  /// Creates the button for a timer with [remaining] left.
  const MusicSleepTimerButton({
    required this.remaining,
    required this.after,
    required this.onSleepAfter,
    required this.onSleepOff,
    this.onSleepAtChapterEnd,
    this.atChapterEnd = false,
    super.key,
  });

  /// How long until the timer pauses playback; null while it is off.
  final Duration? remaining;

  /// Whether the timer is set to pause at the end of the current chapter.
  final bool atChapterEnd;

  /// The lengths the menu offers.
  final List<Duration> after;

  /// Called with the length picked.
  final ValueChanged<Duration> onSleepAfter;

  /// Called when the end of the chapter is picked. Null leaves it out.
  final VoidCallback? onSleepAtChapterEnd;

  /// Called when the timer is turned off.
  final VoidCallback onSleepOff;

  String _label(Duration d) => d.inMinutes % 60 == 0
      ? (d.inHours == 1 ? '1 hour' : '${d.inHours} hours')
      : '${d.inMinutes} minutes';

  void _open(BuildContext context) {
    final onChapterEnd = onSleepAtChapterEnd;
    showQuarkMenu(
      context,
      position: quarkMenuAnchor(context),
      entries: [
        for (final d in after)
          QuarkMenuEntry(
            key: ValueKey('music_sleep_${d.inMinutes}'),
            label: _label(d),
            onSelected: () => onSleepAfter(d),
          ),
        if (onChapterEnd != null)
          QuarkMenuEntry(
            key: const ValueKey('music_sleep_chapter_end'),
            label: 'End of chapter',
            onSelected: onChapterEnd,
          ),
        if (remaining != null || atChapterEnd)
          QuarkMenuEntry(
            key: const ValueKey('music_sleep_off'),
            label: 'Turn off timer',
            onSelected: onSleepOff,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final left = remaining;
    const icon = Icon(QuarkIcons.bedtime);
    if (left == null && !atChapterEnd) {
      return IconButton(
        tooltip: 'Sleep timer',
        icon: icon,
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size.square(48)),
        ),
        onPressed: () => _open(context),
      );
    }
    final label = left != null ? VideoBadge.format(left) : 'Chapter';
    return Tooltip(
      message: atChapterEnd && left == null
          ? 'Sleep timer: end of chapter'
          : 'Sleep timer',
      child: TextButton.icon(
        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
        icon: icon,
        label: Text(label),
        onPressed: () => _open(context),
      ),
    );
  }
}
