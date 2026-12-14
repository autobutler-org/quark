import 'package:material_ui/material_ui.dart';

import '../models/chapter_item.dart';
import '../theme/quark_tokens.dart';
import 'chapter_markers/chapter_markers_painter.dart';

/// Thin ticks across a seek bar where each chapter of a video starts.
///
/// Lay it over the seek bar, the bar's width: a tick goes at each chapter's
/// start as a fraction of [duration]. The first chapter's tick at the very
/// start is left out, since the bar's own end marks it, and so is any
/// chapter that starts at or past [duration]. It draws nothing while the
/// duration is unknown. It never takes a tap, so scrubbing still reaches the
/// bar, and it is hidden from semantics: the chapter list is how a screen
/// reader reaches chapters.
///
/// Key prefixes: `chapter_markers` on the painted ticks.
///
/// ```dart
/// Stack(
///   alignment: Alignment.center,
///   children: [
///     seekBar,
///     Positioned.fill(
///       child: ChapterMarkers(chapters: chapters, duration: duration),
///     ),
///   ],
/// );
/// ```
class ChapterMarkers extends StatelessWidget {
  /// Creates the ticks for [chapters] on a bar [duration] long.
  const ChapterMarkers({
    required this.chapters,
    required this.duration,
    this.height = 6,
    super.key,
  });

  /// The video's chapters, in start order.
  final List<ChapterItem> chapters;

  /// How long the video runs; zero while it is unknown.
  final Duration duration;

  /// How tall each tick is, centered in the space it is given.
  final double height;

  /// Where each tick goes on a bar [duration] long, as a fraction of its
  /// width.
  static List<double> fractionsFor(
    List<ChapterItem> chapters,
    Duration duration,
  ) {
    if (duration <= Duration.zero) return const [];
    final total = duration.inMicroseconds;
    return [
      for (final chapter in chapters)
        if (chapter.start > Duration.zero && chapter.start < duration)
          chapter.start.inMicroseconds / total,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final fractions = fractionsFor(chapters, duration);
    if (fractions.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Center(
          child: CustomPaint(
            key: const ValueKey('chapter_markers'),
            size: Size(double.infinity, height),
            painter: ChapterMarkersPainter(
              fractions: fractions,
              color: QuarkTokens.of(context).chromeForeground,
            ),
          ),
        ),
      ),
    );
  }
}
