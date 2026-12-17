import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../document_view/quark_document.dart';
import '../document_view/quark_document_view.dart';
import '../layout/quark_app_bar.dart';
import '../models/book_reader_style.dart';
import '../theme/quark_tokens.dart';
import 'book_document_text_style.dart';
import 'quark_book_note_sheet/book_note_sheet_body.dart';
import 'quark_book_note_sheet/book_note_sheet_header.dart';

/// A compact sheet over a book's page showing a footnote or endnote in the
/// reader's own font and colors (#4877).
///
/// The sheet sits over the bottom of the page without moving the text under
/// it, and caps its height at [maxHeightFactor] of the viewport so it never
/// covers the whole page on a phone. A short note shrinks to fit; a long note
/// scrolls inside the sheet, with a "Go to note" action pinned below it when
/// [onGoToNote] is supplied. Nothing animates, so it needs nothing for reduced
/// motion.
///
/// Key prefixes: `book_note_sheet` on the sheet card, `book_note_close` on its
/// close button, `book_note_go_to` on "Go to note", `book_note_block_<n>` on
/// each block in [blocks], and `book_note_link_<n>` on each link inside the
/// note.
///
/// ```dart
/// QuarkBookNoteSheet(
///   blocks: openNote.blocks,
///   style: controller.readerStyle,
///   onClose: controller.closeNote,
///   onGoToNote: controller.goToOpenNote,
/// );
/// ```
class QuarkBookNoteSheet extends StatelessWidget {
  /// Creates a footnote sheet showing [blocks] in [style].
  const QuarkBookNoteSheet({
    required this.blocks,
    required this.onClose,
    this.style = BookReaderStyle.standard,
    this.title = 'Note',
    this.goToNoteLabel = 'Go to note',
    this.maxHeightFactor = defaultMaxHeightFactor,
    this.onGoToNote,
    this.onLinkTap,
    this.onLocatorTap,
    this.onNoteTap,
    this.onImageTap,
    this.imageBuilder,
    super.key,
  }) : assert(
         maxHeightFactor > 0 && maxHeightFactor < 1,
         'maxHeightFactor must keep part of the page visible',
       );

  /// The most of the viewport's height the sheet takes unless the caller says
  /// otherwise, leaving more than half the page in view on a phone.
  static const double defaultMaxHeightFactor = 0.45;

  /// The widest the sheet grows on a wide screen.
  static const double maxWidth = 600;

  /// The note's body blocks from the chapter's block stream.
  final List<QuarkDocumentBlock> blocks;

  /// The reader's typography and colors.
  final BookReaderStyle style;

  /// The sheet's heading.
  final String title;

  /// The label on the link that jumps to the note's full place in the book.
  final String goToNoteLabel;

  /// The most of the viewport's height the sheet may take, between 0 and 1.
  final double maxHeightFactor;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// Called when "Go to note" is tapped; null omits the button.
  final VoidCallback? onGoToNote;

  /// Called with a web address tapped inside the note.
  final ValueChanged<String>? onLinkTap;

  /// Called with an in-book place tapped inside the note.
  final ValueChanged<QuarkDocumentLocator>? onLocatorTap;

  /// Called with a nested note reference tapped inside the note.
  final ValueChanged<QuarkDocumentLocator>? onNoteTap;

  /// Called with an image tapped inside the note.
  final ValueChanged<QuarkDocumentImage>? onImageTap;

  /// Builds an embedded image inside the note; null shows its alt text.
  final QuarkDocumentImageBuilder? imageBuilder;

  void _onRunTap(QuarkDocumentRun run) {
    final locator = run.locator;
    if (locator != null) {
      (run.noteRef ? onNoteTap : onLocatorTap)?.call(locator);
    } else if (run.link case final href?) {
      onLinkTap?.call(href);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final surfaceColor = style.pageColor ?? tokens.card;
    final textColor = style.textColor ?? tokens.foreground;
    final linkColor = style.linkColor ?? tokens.primary;
    final mutedColor = style.textColor == null
        ? tokens.secondaryForeground
        : textColor.withValues(alpha: 0.7);
    final borderColor = style.pageColor != null && style.textColor != null
        ? Color.lerp(style.pageColor, style.textColor, 0.18)!
        : tokens.border;
    final hasRunTap =
        onLinkTap != null || onLocatorTap != null || onNoteTap != null;
    final text = bookDocumentTextStyle(
      style: style,
      tokens: tokens,
      textTheme: textTheme,
      linkKeyPrefix: 'book_note_link_',
      firstLineIndent: 0,
      onRunTap: hasRunTap ? _onRunTap : null,
    );
    final onGoToNote = this.onGoToNote;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < QuarkAppBar.compactBreakpoint;
        final maxHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight * maxHeightFactor
            : 320.0;
        final shape = RoundedRectangleBorder(
          borderRadius: compact
              ? BorderRadius.vertical(top: Radius.circular(tokens.radiusLg))
              : BorderRadius.circular(tokens.radiusLg),
          side: BorderSide(color: borderColor),
        );
        return Padding(
          padding: compact ? EdgeInsets.zero : EdgeInsets.all(tokens.spacingMd),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: compact ? double.infinity : maxWidth,
              maxHeight: maxHeight,
            ),
            child: Material(
              key: const ValueKey('book_note_sheet'),
              color: surfaceColor,
              elevation: 4,
              shape: shape,
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                bottom: compact,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    BookNoteSheetHeader(
                      title: title,
                      textColor: textColor,
                      mutedColor: mutedColor,
                      onClose: onClose,
                    ),
                    Flexible(
                      child: BookNoteSheetBody(
                        blocks: blocks,
                        text: text,
                        paragraphSpacing: style.paragraphSpacing,
                        imageBuilder: imageBuilder,
                        onImageTap: onImageTap,
                      ),
                    ),
                    if (onGoToNote != null)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border(top: BorderSide(color: borderColor)),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.spacingSm,
                            vertical: tokens.spacingXs,
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton(
                              key: const ValueKey('book_note_go_to'),
                              style: TextButton.styleFrom(
                                foregroundColor: linkColor,
                                minimumSize: const Size(
                                  kMinInteractiveDimension,
                                  kMinInteractiveDimension,
                                ),
                              ),
                              onPressed: onGoToNote,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: tokens.spacingXs,
                                children: [
                                  Flexible(
                                    child: Text(
                                      goToNoteLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const Icon(
                                    QuarkIcons.chevron_right,
                                    size: 18,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
