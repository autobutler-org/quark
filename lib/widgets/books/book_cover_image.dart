import 'package:material_ui/material_ui.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';

/// A book's cover image from the Quark's thumbnail route, which answers a
/// book's path with its cover (#4888), through the thumbnail cache. A
/// collection's card shows the cover of one of its books the same way
/// (#4895).
///
/// Fills the `QuarkBookCover` it is built into. While it loads, and when the
/// Quark has no cover to give, it draws nothing, so the cover's drawn
/// placeholder shows instead.
class BookCoverImage extends StatelessWidget {
  /// Shows the cover of the book at [path] on the drive [serial], empty for
  /// the internal drive.
  const BookCoverImage({required this.path, this.serial = '', super.key});

  /// The book's path under its drive's files root.
  final String path;

  /// The drive the book is on; empty for the internal drive.
  final String serial;

  @override
  Widget build(BuildContext context) => Image(
    image: ThumbnailCacheManager.image(
      FilesService.constructThumbnailUrl(path, serial: serial),
    ),
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}
