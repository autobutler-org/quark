import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/services/storage_service.dart' show StorageDevice;
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/slides/slides_error_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything under the Books app bar: the load state, the error or
/// disconnected view, the empty state, or one row per book with its folder
/// and size (#1678). When the books span more than one drive, each row
/// names its drive first, as Docs, Sheets and Slides do (#3980).
///
/// Key prefixes: `book_tile_<path>` on a book on the internal drive, and
/// `book_tile_<serial>_<path>` on any other drive, where the path is the
/// book's path under that drive's files root. [SlidesErrorView]'s
/// `slides_retry` is the retry button.
class BooksBody extends StatelessWidget {
  /// Shows [books], or the state standing in for them.
  const BooksBody({
    required this.loading,
    required this.error,
    required this.books,
    required this.onRetry,
    required this.onOpen,
    super.key,
  });

  /// Whether the first listing is still on its way, with nothing to show.
  final bool loading;

  /// The thrown object from the last refresh, not its message —
  /// [SlidesErrorView] decides what it means.
  final Object? error;

  /// The books to list, in order. A book's [FileNode.deviceName] is shown
  /// only when the books span more than one drive.
  final List<FileNode> books;

  /// Called by the error view's retry button.
  final VoidCallback onRetry;

  /// Called with the book tapped.
  final ValueChanged<FileNode> onOpen;

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: QuarkLoader());
    final error = this.error;
    if (error != null) {
      return SlidesErrorView(
        error: error,
        action: 'load your books',
        onRetry: onRetry,
      );
    }
    if (books.isEmpty) {
      // Scrollable, so a phone, whose bar has no refresh button, can still
      // pull an empty list to refresh it (#4150).
      return const CustomScrollView(
        physics: AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyStateWidget(
              icon: QuarkIcons.menu_book_outlined,
              headline: 'No books yet',
              subtext: 'PDF and EPUB files you add to Files show up here.',
            ),
          ),
        ],
      );
    }
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    // The drive only tells rows apart when they span more than one (#2272).
    final showDrive = {for (final b in books) b.deviceSerial}.length > 1;
    return ListView.separated(
      itemCount: books.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final book = books[i];
        final slash = book.apiPath.lastIndexOf('/');
        final folder = slash < 0 ? '' : book.apiPath.substring(0, slash);
        final tile = book.deviceSerial.isEmpty
            ? 'book_tile_${book.apiPath}'
            : 'book_tile_${book.deviceSerial}_${book.apiPath}';
        return ListTile(
          key: ValueKey(tile),
          contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
          minTileHeight: kMinInteractiveDimension,
          minVerticalPadding: tokens.spacingSm,
          horizontalTitleGap: tokens.spacingSm,
          leading: QuarkFileIcon(
            kind: fileIconKindForName(book.name),
            size: 24,
          ),
          title: Text(
            book.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
          subtitle: Text(
            [
              if (showDrive && book.deviceName.isNotEmpty) book.deviceName,
              if (folder.isNotEmpty) folder,
              StorageDevice.formatBytes(book.size),
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.mutedForeground,
            ),
          ),
          onTap: () => onOpen(book),
        );
      },
    );
  }
}
