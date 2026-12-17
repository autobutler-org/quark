import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Quiet, non-blocking notice shown in the book reader when a book opens at a
/// newer place saved on another device (#4849), and in the PDF reader when a
/// PDF does (#4902).
///
/// Offers **Go back** to jump to this device's previous place, when the
/// reader knows it, and a dismiss button, without blocking reading or asking
/// a modal question.
///
/// Keys: `book_resume_notice`, `book_resume_go_back`, `book_resume_dismiss`.
class BookResumeNotice extends StatelessWidget {
  /// Plain-words notice text, e.g. `"Picked up where you left off on Dana's iPad"`.
  final String message;

  /// Jumps back to this device's previous place; null leaves Go back out,
  /// as in the PDF reader, which keeps no place of its own on the device.
  final VoidCallback? onGoBack;

  /// Dismisses the notice without moving.
  final VoidCallback onDismiss;

  /// Creates the non-blocking other-device resume notice.
  const BookResumeNotice({
    required this.message,
    required this.onDismiss,
    this.onGoBack,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textStyle = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: tokens.foreground);

    return Semantics(
      liveRegion: true,
      container: true,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: QuarkBookView.maxLineWidthFor(BookReaderStyle.standard),
          ),
          child: Material(
            key: const ValueKey('book_resume_notice'),
            color: tokens.card,
            elevation: 2,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: tokens.border),
              borderRadius: BorderRadius.circular(tokens.radiusMd),
            ),
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                tokens.spacingMd,
                tokens.spacingXs,
                tokens.spacingXs,
                tokens.spacingXs,
              ),
              child: Row(
                children: [
                  Icon(
                    QuarkIcons.devices,
                    size: 18,
                    color: tokens.secondaryForeground,
                  ),
                  SizedBox(width: tokens.spacingSm),
                  Expanded(child: Text(message, style: textStyle)),
                  if (onGoBack != null)
                    TextButton(
                      key: const ValueKey('book_resume_go_back'),
                      onPressed: onGoBack,
                      child: const Text('Go back'),
                    ),
                  IconButton(
                    key: const ValueKey('book_resume_dismiss'),
                    onPressed: onDismiss,
                    tooltip: 'Dismiss',
                    icon: Icon(
                      QuarkIcons.close,
                      size: 18,
                      color: tokens.secondaryForeground,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
