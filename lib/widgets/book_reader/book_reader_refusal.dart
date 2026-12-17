import 'package:material_ui/material_ui.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What the book reader shows in place of a book whose pages it cannot
/// draw (#4842): why, in plain words from [Errors.bookRefusal], and the ways
/// on: Download, and for a fixed-layout book Open with… where this device
/// can hand a file to another app.
///
/// Keys: `book_refusal_download` and `book_refusal_open_with`.
class BookReaderRefusal extends StatelessWidget {
  /// Why the pages cannot be shown.
  final BookRefusalCode code;

  /// Saves the book to this device.
  final VoidCallback onDownload;

  /// Opens the book in another app; null leaves the button out.
  final VoidCallback? onOpenWith;

  const BookReaderRefusal({
    required this.code,
    required this.onDownload,
    this.onOpenWith,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final onOpenWith = code == BookRefusalCode.fixedLayout
        ? this.onOpenWith
        : null;
    return EmptyStateWidget(
      icon: code == BookRefusalCode.protected
          ? QuarkIcons.lock_outline
          : QuarkIcons.menu_book_outlined,
      headline: Errors.bookRefusal(code),
      action: Wrap(
        alignment: WrapAlignment.center,
        spacing: QuarkTokens.of(context).spacingSm,
        runSpacing: QuarkTokens.of(context).spacingSm,
        children: [
          FilledButton.icon(
            key: const ValueKey('book_refusal_download'),
            onPressed: onDownload,
            icon: const Icon(QuarkIcons.download_outlined),
            label: const Text('Download'),
          ),
          if (onOpenWith != null)
            OutlinedButton.icon(
              key: const ValueKey('book_refusal_open_with'),
              onPressed: onOpenWith,
              icon: const Icon(QuarkIcons.open_in_new),
              label: const Text('Open with…'),
            ),
        ],
      ),
    );
  }
}
