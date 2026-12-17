import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_reading_mode.dart';
import '../theme/quark_tokens.dart';

/// The "Page turning" section in a book reader's "Text and page" panel (#4915):
/// lets the reader start or stop hands-free reading (auto page turn in paged
/// mode, auto-scroll in scrolling mode) and choose whether to stop at the end
/// of each chapter.
///
/// It holds no state of its own; [active] and [stopAtChapterEnd] come from the
/// caller, and interactions report back through [onToggleAutoAdvance] and
/// [onStopAtChapterEndChanged].
///
/// Keys: `reader_auto_advance_toggle` on the start/stop button and
/// `reader_stop_at_chapter_end` on the chapter-end switch.
///
/// ```dart
/// QuarkReaderPageTurningControl(
///   active: controller.autoAdvanceActive,
///   stopAtChapterEnd: settings.stopAtChapterEnd,
///   mode: controller.readingMode,
///   wordsPerMinute: controller.autoAdvanceWpm,
///   onToggleAutoAdvance: controller.toggleAutoAdvance,
///   onStopAtChapterEndChanged: controller.setStopAtChapterEnd,
/// );
/// ```
class QuarkReaderPageTurningControl extends StatelessWidget {
  /// Creates the "Page turning" section of the reader settings panel.
  const QuarkReaderPageTurningControl({
    required this.active,
    required this.stopAtChapterEnd,
    required this.onToggleAutoAdvance,
    required this.onStopAtChapterEndChanged,
    this.mode = BookReadingMode.paged,
    this.wordsPerMinute,
    this.label = 'Page turning',
    super.key,
  });

  /// Minimum height of the start/stop button, clearing the 48dp touch
  /// guideline.
  static const double minButtonHeight = 48;

  /// Whether hands-free auto-advance is currently running or paused.
  final bool active;

  /// Whether auto-advance stops automatically when the current chapter ends.
  final bool stopAtChapterEnd;

  /// Whether the reader is currently in paged or scrolling mode.
  final BookReadingMode mode;

  /// Optional current reading speed in words per minute shown beside the
  /// section heading.
  final int? wordsPerMinute;

  /// Called when the reader taps the start or stop button.
  final VoidCallback onToggleAutoAdvance;

  /// Called when the "Stop at chapter end" switch is flipped.
  final ValueChanged<bool> onStopAtChapterEndChanged;

  /// Heading over the section.
  final String label;

  String get _buttonLabel => switch ((mode, active)) {
    (BookReadingMode.paged, false) => 'Start auto page turn',
    (BookReadingMode.paged, true) => 'Stop auto page turn',
    (BookReadingMode.scrolling, false) => 'Start auto-scroll',
    (BookReadingMode.scrolling, true) => 'Stop auto-scroll',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final buttonStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(
        Size.fromHeight(minButtonHeight),
      ),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
      ),
    );
    final wpm = wordsPerMinute;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Row(
          spacing: tokens.spacingSm,
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (wpm != null)
              Text(
                '$wpm wpm',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        active
            ? OutlinedButton.icon(
                key: const ValueKey('reader_auto_advance_toggle'),
                style: buttonStyle,
                icon: const Icon(QuarkIcons.stop),
                label: Text(_buttonLabel),
                onPressed: onToggleAutoAdvance,
              )
            : FilledButton.icon(
                key: const ValueKey('reader_auto_advance_toggle'),
                style: buttonStyle,
                icon: const Icon(QuarkIcons.play_arrow),
                label: Text(_buttonLabel),
                onPressed: onToggleAutoAdvance,
              ),
        SwitchListTile(
          key: const ValueKey('reader_stop_at_chapter_end'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Stop at chapter end'),
          subtitle: const Text('Stop moving on its own when a chapter ends.'),
          value: stopAtChapterEnd,
          onChanged: onStopAtChapterEndChanged,
        ),
      ],
    );
  }
}
