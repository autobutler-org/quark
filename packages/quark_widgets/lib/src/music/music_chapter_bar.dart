import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/chapter_item.dart';
import '../theme/quark_tokens.dart';

/// The chapter row of a long audio file, such as an audiobook: the chapter
/// playing at [position] ("Chapter 3 of 12" over its name), with buttons to
/// the previous and next chapter.
///
/// It seeks nothing itself: each button calls [onSeek] with where to go.
/// Previous goes back to the start of the chapter playing, or, within
/// [restartWithin] of that start, to the chapter before, as a player's
/// previous-track button does. Next goes to the next chapter's start and is
/// disabled in the last one. Tapping the name calls [onOpenList], for the
/// caller to show every chapter. It draws nothing when [chapters] is empty.
/// Nothing animates.
///
/// Key prefixes: `music_chapter_bar_previous`, `music_chapter_bar_next` and
/// `music_chapter_bar_title`.
///
/// ```dart
/// MusicChapterBar(
///   chapters: chapters,
///   position: player.value.position,
///   onSeek: player.seekTo,
///   onOpenList: showChapters,
/// );
/// ```
class MusicChapterBar extends StatelessWidget {
  /// Creates the row for [chapters] at [position].
  const MusicChapterBar({
    required this.chapters,
    required this.position,
    required this.onSeek,
    this.onOpenList,
    super.key,
  });

  /// How far into a chapter previous still goes to the chapter before.
  static const restartWithin = Duration(seconds: 3);

  /// The file's chapters, in start order.
  final List<ChapterItem> chapters;

  /// Where playback is now, which picks the chapter shown.
  final Duration position;

  /// Called with the position the previous or next button goes to.
  final ValueChanged<Duration> onSeek;

  /// Called when the chapter's name is tapped. Null leaves the name doing nothing when tapped.
  final VoidCallback? onOpenList;

  @override
  Widget build(BuildContext context) {
    if (chapters.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final index = ChapterItem.indexAt(chapters, position);
    final shown = index < 0 ? 0 : index;
    final Duration previous;
    if (index < 0) {
      previous = Duration.zero;
    } else if (position - chapters[index].start > restartWithin || index == 0) {
      previous = chapters[index].start;
    } else {
      previous = chapters[index - 1].start;
    }
    final next = index + 1 < chapters.length ? chapters[index + 1] : null;
    return Row(
      children: [
        IconButton(
          key: const ValueKey('music_chapter_bar_previous'),
          tooltip: 'Previous chapter',
          icon: const Icon(QuarkIcons.chevron_left),
          onPressed: () => onSeek(previous),
        ),
        Expanded(
          child: Semantics(
            button: onOpenList != null,
            label: 'Chapters',
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: const ValueKey('music_chapter_bar_title'),
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              onTap: onOpenList,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        'Chapter ${shown + 1} of ${chapters.length}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: tokens.mutedForeground,
                        ),
                      ),
                      Text(
                        chapters[shown].labelAt(shown),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('music_chapter_bar_next'),
          tooltip: 'Next chapter',
          icon: const Icon(QuarkIcons.chevron_right),
          onPressed: next == null ? null : () => onSeek(next.start),
        ),
      ],
    );
  }
}
