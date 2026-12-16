import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import 'music_audiobook_controls/music_skip_button.dart';
import 'music_audiobook_controls/music_sleep_timer_button.dart';

/// The controls a long listen needs, for an audiobook or a long recording:
/// skip back and forward, a sleep timer, and bookmarks. They sit in the
/// player's body, under the transport, since a phone's app bar has no room.
///
/// It plays nothing itself. The skip buttons call [onSkipBack] and
/// [onSkipForward]; their glyphs show [skipBackBy] and [skipForwardBy]. The
/// sleep timer button shows [sleepRemaining] while the timer runs and opens a
/// menu of [sleepAfter]'s lengths, the end of the chapter when
/// [onSleepAtChapterEnd] is set, and turning it off. The bookmark buttons
/// call [onAddBookmark] and [onOpenBookmarks]. Nothing animates. The row
/// wraps when it is too narrow for one line.
///
/// Key prefixes: `music_audiobook_skip_back`, `music_audiobook_skip_forward`,
/// `music_audiobook_sleep`, `music_audiobook_add_bookmark` and
/// `music_audiobook_bookmarks` on the buttons; the sleep menu's rows are
/// `music_sleep_<minutes>`, `music_sleep_chapter_end` and `music_sleep_off`.
///
/// ```dart
/// MusicAudiobookControls(
///   onSkipBack: player.skipBack,
///   onSkipForward: player.skipForward,
///   sleepRemaining: player.sleepRemaining,
///   onSleepAfter: player.sleepAfter,
///   onSleepAtChapterEnd: hasChapters ? sleepAtChapterEnd : null,
///   onSleepOff: player.cancelSleep,
///   onAddBookmark: addBookmark,
///   onOpenBookmarks: showBookmarks,
/// );
/// ```
class MusicAudiobookControls extends StatelessWidget {
  /// Creates the row.
  const MusicAudiobookControls({
    required this.onSkipBack,
    required this.onSkipForward,
    required this.sleepRemaining,
    required this.onSleepAfter,
    required this.onSleepOff,
    required this.onAddBookmark,
    required this.onOpenBookmarks,
    this.onSleepAtChapterEnd,
    this.skipBackBy = const Duration(seconds: 15),
    this.skipForwardBy = const Duration(seconds: 30),
    this.sleepAfter = defaultSleepAfter,
    super.key,
  });

  /// The sleep timer lengths offered when the caller names none.
  static const defaultSleepAfter = [
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(minutes: 45),
    Duration(minutes: 60),
  ];

  /// Called when the skip back button is pressed. Null disables it.
  final VoidCallback? onSkipBack;

  /// Called when the skip forward button is pressed. Null disables it.
  final VoidCallback? onSkipForward;

  /// How far skip back goes, drawn on its button.
  final Duration skipBackBy;

  /// How far skip forward goes, drawn on its button.
  final Duration skipForwardBy;

  /// How long until the sleep timer pauses playback; null while it is off.
  final Duration? sleepRemaining;

  /// The sleep timer lengths the menu offers.
  final List<Duration> sleepAfter;

  /// Called with the sleep timer length picked.
  final ValueChanged<Duration> onSleepAfter;

  /// Called when the end of the chapter is picked for the sleep timer. Null
  /// leaves it out of the menu, for a file without chapters.
  final VoidCallback? onSleepAtChapterEnd;

  /// Called when the sleep timer is turned off.
  final VoidCallback onSleepOff;

  /// Called when the add bookmark button is pressed. Null disables it.
  final VoidCallback? onAddBookmark;

  /// Called when the bookmarks button is pressed. Null disables it.
  final VoidCallback? onOpenBookmarks;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        MusicSkipButton(
          key: const ValueKey('music_audiobook_skip_back'),
          by: skipBackBy,
          forward: false,
          onPressed: onSkipBack,
        ),
        MusicSleepTimerButton(
          key: const ValueKey('music_audiobook_sleep'),
          remaining: sleepRemaining,
          after: sleepAfter,
          onSleepAfter: onSleepAfter,
          onSleepAtChapterEnd: onSleepAtChapterEnd,
          onSleepOff: onSleepOff,
        ),
        IconButton(
          key: const ValueKey('music_audiobook_add_bookmark'),
          tooltip: 'Add bookmark',
          icon: const Icon(QuarkIcons.bookmark_add),
          onPressed: onAddBookmark,
        ),
        IconButton(
          key: const ValueKey('music_audiobook_bookmarks'),
          tooltip: 'Bookmarks',
          icon: const Icon(QuarkIcons.bookmarks),
          onPressed: onOpenBookmarks,
        ),
        MusicSkipButton(
          key: const ValueKey('music_audiobook_skip_forward'),
          by: skipForwardBy,
          forward: true,
          onPressed: onSkipForward,
        ),
      ],
    );
  }
}
