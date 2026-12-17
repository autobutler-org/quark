import 'package:material_ui/material_ui.dart';
import 'package:quark/models/book.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';

/// A book's cover image from the Quark's thumbnail route, which answers a
/// book's path with its cover (#4888), through the thumbnail cache.
///
/// Fills the `QuarkBookCover` it is built into. While it loads, and when the
/// Quark has no cover to give, it draws nothing, so the cover's drawn
/// placeholder shows instead.
class BookCoverImage extends StatelessWidget {
  /// Shows [book]'s cover.
  const BookCoverImage({required this.book, super.key});

  /// The book whose cover to show.
  final Book book;

  @override
  Widget build(BuildContext context) => Image(
    image: ThumbnailCacheManager.image(
      FilesService.constructThumbnailUrl(book.path, serial: book.deviceSerial),
    ),
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}
