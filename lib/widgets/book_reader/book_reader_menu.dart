import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The book reader's "More" menu in its top bar (#4842): Download, Open
/// with… where this device can hand a file to another app, and for a PDF
/// on the web, Open in the browser's viewer (#4902).
///
/// Keys: `book_reader_menu` on the button, `book_reader_download`,
/// `book_reader_open_with` and `book_reader_open_in_browser` on the
/// entries.
class BookReaderMenu extends StatelessWidget {
  /// Saves the book to this device.
  final VoidCallback onDownload;

  /// Opens the book in another app; null leaves the entry out, as on the web.
  final VoidCallback? onOpenWith;

  /// Opens the file in the browser's own viewer, for printing or filling in
  /// a form; null leaves the entry out.
  final VoidCallback? onOpenInBrowser;

  const BookReaderMenu({
    required this.onDownload,
    this.onOpenWith,
    this.onOpenInBrowser,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final onOpenWith = this.onOpenWith;
    final onOpenInBrowser = this.onOpenInBrowser;
    return QuarkBarMenuButton(
      buttonKey: const ValueKey('book_reader_menu'),
      icon: QuarkIcons.more_vert,
      tooltip: 'More',
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('book_reader_download'),
          leadingIcon: const Icon(QuarkIcons.download_outlined),
          onPressed: onDownload,
          child: const Text('Download'),
        ),
        if (onOpenWith != null)
          MenuItemButton(
            key: const ValueKey('book_reader_open_with'),
            leadingIcon: const Icon(QuarkIcons.open_in_new),
            onPressed: onOpenWith,
            child: const Text('Open with…'),
          ),
        if (onOpenInBrowser != null)
          MenuItemButton(
            key: const ValueKey('book_reader_open_in_browser'),
            leadingIcon: const Icon(QuarkIcons.open_in_browser),
            onPressed: onOpenInBrowser,
            child: const Text("Open in the browser's viewer"),
          ),
      ],
    );
  }
}
