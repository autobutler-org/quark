import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// What a reader sees after the last page of a book: "You've reached the end",
/// an optional [nextUp] section when another book follows in the series, and
/// actions to finish the book or return to the library.
///
/// **Mark as finished** shows only while [finished] is false. **Back to Books**
/// is always shown. It sits centered in a column no wider than [maxWidth], so
/// it reads the same at the end of a phone's page and a wide one. Nothing
/// animates except the busy loader when [isMarkingFinished] is true, which
/// uses `QuarkLoader` and honors reduced motion.
///
/// Keys: `book_end_finish` on **Mark as finished**, and `book_end_back` on
/// **Back to Books**.
///
/// ```dart
/// QuarkBookEndPanel(
///   finished: false,
///   onMarkFinished: markFinished,
///   onBackToBooks: goToBooks,
/// );
/// ```
class QuarkBookEndPanel extends StatelessWidget {
  /// Creates the end-of-book panel.
  const QuarkBookEndPanel({
    required this.finished,
    this.isMarkingFinished = false,
    this.onMarkFinished,
    this.onBackToBooks,
    this.nextUp,
    super.key,
  });

  /// The widest the block grows.
  static const double maxWidth = 360;

  /// Whether the book is already marked finished; hides **Mark as finished**.
  final bool finished;

  /// Whether a **Mark as finished** request is in flight; disables the button
  /// and shows a small loader beside its label.
  final bool isMarkingFinished;

  /// Called when **Mark as finished** is tapped; null disables the button when
  /// [finished] is false.
  final VoidCallback? onMarkFinished;

  /// Called when **Back to Books** is tapped; null disables the button.
  final VoidCallback? onBackToBooks;

  /// Optional widget shown above the actions when a next book follows in the
  /// series, such as a `QuarkBookNextUp` with `showHeading: false`.
  final Widget? nextUp;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final nextUp = this.nextUp;
    final finishLabel = isMarkingFinished
        ? Row(
            mainAxisSize: MainAxisSize.min,
            spacing: tokens.spacingXs,
            children: const [QuarkLoader(size: 16), Text('Mark as finished')],
          )
        : const Text('Mark as finished');
    final finishPressed = isMarkingFinished ? null : onMarkFinished;
    final backLabel = const Text('Back to Books');

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingMd,
            vertical: tokens.spacingXl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: tokens.spacingMd,
            children: [
              Divider(height: 1, color: tokens.border),
              Text(
                "You've reached the end",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: tokens.foreground,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              ?nextUp,
              Wrap(
                alignment: WrapAlignment.center,
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  if (!finished)
                    nextUp == null
                        ? FilledButton(
                            key: const ValueKey('book_end_finish'),
                            onPressed: finishPressed,
                            child: finishLabel,
                          )
                        : OutlinedButton(
                            key: const ValueKey('book_end_finish'),
                            onPressed: finishPressed,
                            child: finishLabel,
                          ),
                  finished && nextUp == null
                      ? FilledButton(
                          key: const ValueKey('book_end_back'),
                          onPressed: onBackToBooks,
                          child: backLabel,
                        )
                      : OutlinedButton(
                          key: const ValueKey('book_end_back'),
                          onPressed: onBackToBooks,
                          child: backLabel,
                        ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
