import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_offline_state.dart';
import '../theme/quark_tokens.dart';
import 'book_offline_badge.dart';

/// A book's cover at a book's shape, 2 wide by 3 tall: the image from
/// [coverBuilder] over a drawn placeholder, with the reader's progress on it.
///
/// The placeholder is the title and author set on a plain board, tinted by a
/// color picked from the title among [QuarkTokens.eventColors], so the same
/// book always looks the same. It is drawn under the image too, so it shows
/// while the image loads and stays when the image fails, as long as the
/// builder draws nothing on failure. A cover narrower than
/// [compactWidth] has no room for words and shows a book glyph instead.
///
/// A started book has a thin progress bar along the bottom; a finished one a
/// check in the corner instead. A PDF wears a small "PDF" badge and an
/// audiobook wears an "AUDIO" badge. A compact cover leaves the check and the
/// badge to the words beside it. Nothing animates, so reduced motion needs
/// nothing here.
///
/// Key prefixes: `book_cover_placeholder` on the board, `book_cover_progress`
/// on the progress bar, `book_cover_finished` on the check, `book_cover_pdf`
/// on the PDF badge, and `book_cover_audiobook` on the audiobook badge.
///
/// ```dart
/// QuarkBookCover(
///   title: 'Pride and Prejudice',
///   author: 'Jane Austen',
///   progress: 0.4,
///   coverBuilder: (context) => Image.network(coverUrl, fit: BoxFit.cover),
/// );
/// ```
class QuarkBookCover extends StatelessWidget {
  /// Draws the cover of the book called [title].
  const QuarkBookCover({
    required this.title,
    this.author = '',
    this.coverBuilder,
    this.progress = 0,
    this.finished = false,
    this.isPdf = false,
    this.isAudiobook = false,
    this.offlineState,
    this.savedOfflineLabel = 'Saved on this phone',
    super.key,
  });

  /// Below this width the placeholder shows a glyph rather than words, and
  /// the check and the badge are left out.
  static const double compactWidth = 96;

  /// The book's title, set on the placeholder and read by screen readers.
  final String title;

  /// The book's authors on one line, set under the title; empty for none.
  final String author;

  /// Builds the cover image that fills the shape. Null shows only the
  /// placeholder. The builder should draw nothing when the image fails, so
  /// the placeholder under it shows through.
  final WidgetBuilder? coverBuilder;

  /// How far the reader has got, 0 to 1. Above zero, and not [finished],
  /// shows the progress bar.
  final double progress;

  /// Whether the book is finished, which shows the check.
  final bool finished;

  /// Whether the book is a PDF, which shows the badge.
  final bool isPdf;

  /// Whether the book is an audiobook, which shows the audio badge and a
  /// headphones glyph on a compact placeholder.
  final bool isAudiobook;

  /// On-device offline status; non-null draws a compact saved mark or progress
  /// ring in the top-left corner on non-compact covers.
  final BookOfflineItemState? offlineState;

  /// Semantic label used when [offlineState] is saved.
  final String savedOfflineLabel;

  /// The tint for [title]: the same for the same title, on every platform.
  static Color colorFor(String title, QuarkTokens tokens) {
    var hash = 0;
    for (final unit in title.codeUnits) {
      hash = (hash * 31 + unit) & 0x3fffffff;
    }
    final colors = tokens.eventColors;
    return colors[hash % colors.length];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final coverBuilder = this.coverBuilder;
    final accent = colorFor(title, tokens);
    return Semantics(
      image: true,
      label: author.isEmpty ? 'Cover of $title' : 'Cover of $title by $author',
      excludeSemantics: true,
      child: AspectRatio(
        aspectRatio: 2 / 3,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < compactWidth;
              return Stack(
                fit: StackFit.expand,
                children: [
                  DecoratedBox(
                    key: const ValueKey('book_cover_placeholder'),
                    decoration: BoxDecoration(
                      color: Color.alphaBlend(
                        accent.withValues(alpha: 0.2),
                        tokens.card,
                      ),
                      border: Border(
                        left: BorderSide(color: accent, width: compact ? 4 : 8),
                      ),
                    ),
                    child: compact
                        ? Center(
                            child: Icon(
                              isAudiobook
                                  ? QuarkIcons.headphones
                                  : QuarkIcons.menu_book_outlined,
                              color: tokens.mutedForeground,
                              size: 20,
                            ),
                          )
                        : Padding(
                            padding: EdgeInsets.all(tokens.spacingSm),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(height: tokens.spacingMd),
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 4,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: tokens.foreground,
                                      fontWeight: FontWeight.w700,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                                if (author.isNotEmpty) ...[
                                  SizedBox(height: tokens.spacingXs),
                                  Flexible(
                                    child: Text(
                                      author,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: tokens.mutedForeground,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                  ),
                  if (coverBuilder != null) coverBuilder(context),
                  if (offlineState != null &&
                      offlineState!.status != BookOfflineStatus.notSaved &&
                      !compact)
                    Positioned(
                      top: tokens.spacingXs,
                      left: tokens.spacingXs,
                      child: BookOfflineBadge(
                        state: offlineState!,
                        savedLabel: savedOfflineLabel,
                        compact: true,
                        keyPrefix: 'book_cover_offline',
                      ),
                    ),
                  if ((isPdf || isAudiobook) && !compact)
                    Positioned(
                      top: tokens.spacingXs,
                      right: tokens.spacingXs,
                      child: DecoratedBox(
                        key: ValueKey(
                          isPdf ? 'book_cover_pdf' : 'book_cover_audiobook',
                        ),
                        decoration: BoxDecoration(
                          color: tokens.card,
                          border: Border.all(color: tokens.border),
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.spacingXs,
                          ),
                          child: Text(
                            isPdf ? 'PDF' : 'AUDIO',
                            style: TextStyle(
                              color: tokens.cardForeground,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (finished && !compact)
                    Positioned(
                      right: tokens.spacingXs,
                      bottom: tokens.spacingXs,
                      child: DecoratedBox(
                        key: const ValueKey('book_cover_finished'),
                        decoration: BoxDecoration(
                          color: tokens.primary,
                          shape: BoxShape.circle,
                          border: Border.all(color: tokens.card, width: 2),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            QuarkIcons.check,
                            color: tokens.primaryForeground,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                  if (!finished && progress > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        key: const ValueKey('book_cover_progress'),
                        value: progress.clamp(0.0, 1.0),
                        minHeight: compact ? 3 : 5,
                        color: tokens.primary,
                        backgroundColor: tokens.border,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
