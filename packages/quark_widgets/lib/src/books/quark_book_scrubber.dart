import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'quark_book_scrubber/book_scrubber_painter.dart';

/// A bar across the whole book for moving far in it: a track from the first
/// page to the last with a tick where each chapter starts, a thumb at the
/// reader's place, and a Previous chapter and a Next chapter button at its
/// ends.
///
/// Above the thumb a label names where it is, "Chapter 12 · 43%": the name
/// of the chapter under the thumb from [chapterNames] and how far through
/// the book it is. Dragging the thumb moves the label with it, and letting
/// go calls [onSeek] with where it was let go, from 0 to 1; a tap on the
/// track calls it with the place tapped. Nothing moves until then, so
/// looking is free. The buttons call [onChapterSelected] with the chapter
/// before or after the one the reader is in, so nobody has to drag; a
/// screen reader's increase and decrease do the same. Nothing animates, so
/// it needs nothing for reduced motion.
///
/// A PDF passes each page as a "chapter" (#4902): [stepNoun] `'page'` makes
/// the buttons Previous page and Next page, and [showTicks] false leaves out
/// a tick per page, which on a long PDF would be a solid bar.
///
/// It holds only the drag in progress. [progress] is the reader's place, and
/// [chapterStarts] where each chapter starts, both from 0 to 1, in reading
/// order; [chapterNames] has one name per start.
///
/// Key prefixes: `book_scrubber` on the track, `book_scrubber_label` on the
/// label, and `book_scrubber_previous` and `book_scrubber_next` on the
/// buttons.
///
/// ```dart
/// QuarkBookScrubber(
///   progress: controller.progress,
///   chapterStarts: controller.chapterStarts,
///   chapterNames: controller.chapterNames,
///   onSeek: controller.goToFraction,
///   onChapterSelected: controller.goToChapter,
/// );
/// ```
class QuarkBookScrubber extends StatefulWidget {
  /// Creates the scrubber at [progress].
  const QuarkBookScrubber({
    required this.progress,
    required this.chapterStarts,
    required this.chapterNames,
    required this.onSeek,
    required this.onChapterSelected,
    this.stepNoun = 'chapter',
    this.showTicks = true,
    super.key,
  }) : assert(
         chapterStarts.length == chapterNames.length,
         'one name per chapter',
       );

  /// The square every button takes and the height of the track: larger
  /// than the 48dp minimum, for readers who find small targets hard.
  static const double targetSize = 56;

  /// How far through the book the reader is, from 0 to 1.
  final double progress;

  /// Where each chapter starts, from 0 to 1, in reading order.
  final List<double> chapterStarts;

  /// Each chapter's name for the label, one per [chapterStarts] entry.
  final List<String> chapterNames;

  /// Called with the place, from 0 to 1, the thumb was let go or the track
  /// was tapped.
  final ValueChanged<double> onSeek;

  /// Called with the index of the chapter to go to.
  final ValueChanged<int> onChapterSelected;

  /// What one step is called in the buttons' tooltips, lowercase: "Previous
  /// chapter", or "Previous page" for `'page'`.
  final String stepNoun;

  /// Whether a tick marks each start in [chapterStarts].
  final bool showTicks;

  @override
  State<QuarkBookScrubber> createState() => _QuarkBookScrubberState();
}

class _QuarkBookScrubberState extends State<QuarkBookScrubber> {
  double? _drag;

  /// The chapter [fraction] falls in; -1 with no chapters.
  int _chapterAt(double fraction) {
    var chapter = widget.chapterStarts.isEmpty ? -1 : 0;
    for (final (index, start) in widget.chapterStarts.indexed) {
      if (start <= fraction + 1e-9) chapter = index;
    }
    return chapter;
  }

  String _labelAt(double fraction) {
    final percent = '${(fraction * 100).round()}%';
    final chapter = _chapterAt(fraction);
    return chapter < 0 ? percent : '${widget.chapterNames[chapter]} · $percent';
  }

  double _fractionAt(double x, double width) {
    final track = width - 2 * BookScrubberPainter.inset;
    if (track <= 0) return 0;
    return ((x - BookScrubberPainter.inset) / track).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final shown = (_drag ?? widget.progress).clamp(0.0, 1.0);
    final current = _chapterAt(widget.progress.clamp(0.0, 1.0));
    final previous = current > 0 ? current - 1 : null;
    final next = current >= 0 && current < widget.chapterStarts.length - 1
        ? current + 1
        : null;
    final label = _labelAt(shown);
    const buttonStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(
        Size.square(QuarkBookScrubber.targetSize),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
          child: Align(
            // Over the thumb, kept inside the bar at either end.
            alignment: Alignment(shown * 2 - 1, 0),
            child: Text(
              label,
              key: const ValueKey('book_scrubber_label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: _drag == null ? tokens.secondaryForeground : null,
              ),
            ),
          ),
        ),
        Row(
          children: [
            IconButton(
              key: const ValueKey('book_scrubber_previous'),
              tooltip: 'Previous ${widget.stepNoun}',
              icon: const Icon(QuarkIcons.skip_previous),
              iconSize: 28,
              style: buttonStyle,
              onPressed: previous == null
                  ? null
                  : () => widget.onChapterSelected(previous),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => Semantics(
                  slider: true,
                  label: 'Place in the book',
                  value: label,
                  increasedValue: next == null
                      ? null
                      : widget.chapterNames[next],
                  decreasedValue: previous == null
                      ? null
                      : widget.chapterNames[previous],
                  onIncrease: next == null
                      ? null
                      : () => widget.onChapterSelected(next),
                  onDecrease: previous == null
                      ? null
                      : () => widget.onChapterSelected(previous),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const ValueKey('book_scrubber'),
                      behavior: HitTestBehavior.opaque,
                      // The Semantics above speaks for it, chapter by chapter.
                      excludeFromSemantics: true,
                      onTapUp: (details) => widget.onSeek(
                        _fractionAt(
                          details.localPosition.dx,
                          constraints.maxWidth,
                        ),
                      ),
                      onHorizontalDragStart: (details) => setState(
                        () => _drag = _fractionAt(
                          details.localPosition.dx,
                          constraints.maxWidth,
                        ),
                      ),
                      onHorizontalDragUpdate: (details) => setState(
                        () => _drag = _fractionAt(
                          details.localPosition.dx,
                          constraints.maxWidth,
                        ),
                      ),
                      onHorizontalDragEnd: (_) {
                        final drag = _drag;
                        setState(() => _drag = null);
                        if (drag != null) widget.onSeek(drag);
                      },
                      onHorizontalDragCancel: () =>
                          setState(() => _drag = null),
                      child: SizedBox(
                        height: QuarkBookScrubber.targetSize,
                        child: CustomPaint(
                          painter: BookScrubberPainter(
                            value: shown,
                            ticks: widget.showTicks
                                ? widget.chapterStarts
                                : const [],
                            trackColor: tokens.border,
                            fillColor: tokens.primary,
                            tickColor: tokens.mutedForeground,
                            thumbColor: tokens.primary,
                            thumbBorderColor: tokens.card,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('book_scrubber_next'),
              tooltip: 'Next ${widget.stepNoun}',
              icon: const Icon(QuarkIcons.skip_next),
              iconSize: 28,
              style: buttonStyle,
              onPressed: next == null
                  ? null
                  : () => widget.onChapterSelected(next),
            ),
          ],
        ),
      ],
    );
  }
}
