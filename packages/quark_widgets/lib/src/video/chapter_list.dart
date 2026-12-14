import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../layout/quark_section.dart';
import '../models/chapter_item.dart';
import '../photos/video_badge.dart';
import '../theme/quark_tokens.dart';
import 'chapter_list/chapter_list_tile.dart';

/// A video's chapters to jump between: each chapter's start time and name,
/// the one playing at [position] highlighted.
///
/// It decides nothing itself: a tap calls [onSelected] with the chapter's
/// index, and the caller seeks. A chapter with no name shows as
/// "Chapter n". It shows a loader while [isLoading], [error] when the
/// chapters could not be read, and a sentence when there are none. Put it
/// in a sheet or a dialog; it scrolls when it does not fit.
///
/// Key prefixes: `chapter_list_tile_<index>` on each chapter, counting from
/// 0, and `chapter_list_loading`, `chapter_list_error` and
/// `chapter_list_empty` on those states.
///
/// ```dart
/// ChapterList(
///   chapters: const [
///     ChapterItem(start: Duration.zero, title: 'Opening'),
///     ChapterItem(start: Duration(minutes: 5), title: 'The Heist'),
///   ],
///   position: controller.value.position,
///   onSelected: (index) => controller.seekTo(chapters[index].start),
/// );
/// ```
class ChapterList extends StatelessWidget {
  /// Creates the list of [chapters], highlighting the one at [position].
  const ChapterList({
    required this.chapters,
    required this.position,
    required this.onSelected,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The video's chapters, in start order.
  final List<ChapterItem> chapters;

  /// Where playback is now, which picks the highlighted chapter.
  final Duration position;

  /// Called with the index in [chapters] of the chapter tapped.
  final ValueChanged<int> onSelected;

  /// Whether the chapters are still being read.
  final bool isLoading;

  /// Why the chapters could not be read, written by the caller. Null when
  /// they were.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final current = ChapterItem.indexAt(chapters, position);
    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: QuarkSection(
        title: 'Chapters',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (isLoading)
              Padding(
                key: const ValueKey('chapter_list_loading'),
                padding: EdgeInsets.all(tokens.spacingSm),
                child: const Center(child: QuarkLoader(size: 20)),
              )
            else if (error != null)
              Padding(
                padding: EdgeInsets.all(tokens.spacingSm),
                child: Text(
                  error,
                  key: const ValueKey('chapter_list_error'),
                  style: TextStyle(color: tokens.error),
                ),
              )
            else if (chapters.isEmpty)
              Padding(
                padding: EdgeInsets.all(tokens.spacingSm),
                child: Text(
                  'This video has no chapters.',
                  key: const ValueKey('chapter_list_empty'),
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              )
            else
              for (final (index, chapter) in chapters.indexed)
                ChapterListTile(
                  key: ValueKey('chapter_list_tile_$index'),
                  time: VideoBadge.format(chapter.start),
                  label: chapter.labelAt(index),
                  current: index == current,
                  onTap: () => onSelected(index),
                ),
          ],
        ),
      ),
    );
  }
}
