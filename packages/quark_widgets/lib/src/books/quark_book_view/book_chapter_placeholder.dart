import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// Stands in for a chapter whose blocks are loading or could not be loaded.
///
/// It is at least [height] tall, so a chapter arriving under it does not pull
/// the page around, and grows to fit a long error at a large text size.
class BookChapterPlaceholder extends StatelessWidget {
  /// Creates a placeholder for [chapter].
  const BookChapterPlaceholder({
    required this.chapter,
    required this.height,
    required this.textStyle,
    this.error,
    this.onRetry,
    super.key,
  });

  /// The chapter's index, used in the retry button's key.
  final int chapter;

  /// The least height the placeholder takes.
  final double height;

  /// The reader's body text style, so the message matches the page.
  final TextStyle textStyle;

  /// The caller's error sentence; null while the chapter loads.
  final String? error;

  /// Called when Retry is tapped; null leaves the button out.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onRetry = this.onRetry;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingXl),
          child: error == null
              ? Semantics(label: 'Loading chapter', child: const QuarkLoader())
              // Scrolls on a page too short for the error at large text.
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: tokens.spacingMd,
                    children: [
                      Icon(QuarkIcons.error_outline, color: textStyle.color),
                      Text(
                        error,
                        textAlign: TextAlign.center,
                        style: textStyle,
                      ),
                      if (onRetry != null)
                        FilledButton(
                          key: ValueKey('book_chapter_retry_$chapter'),
                          onPressed: onRetry,
                          child: const Text('Retry'),
                        ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
