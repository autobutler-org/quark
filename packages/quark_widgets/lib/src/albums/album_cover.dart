import 'package:material_ui/material_ui.dart';

import '../models/album_item.dart';
import '../theme/quark_tokens.dart';

/// The picture beside an album's name: its cover photo, or its glyph when
/// it has none (#4194).
///
/// The cover is drawn by [coverBuilder], since drawing a photo needs the
/// network, and only for an album whose [AlbumItem.coverId] says it has
/// one. Without either, [fallback] shows, so a row or card keeps its glyph
/// until a cover arrives and wherever a caller leaves covers out.
///
/// Key prefix: `album_cover_<id>` on the cover, which is only rendered when
/// there is one.
///
/// ```dart
/// AlbumCover(
///   album: album,
///   size: 24,
///   coverBuilder: (context, album) => Image.network(coverUrl(album)),
///   fallback: const Icon(QuarkIcons.photo_album_outlined, size: 16),
/// );
/// ```
class AlbumCover extends StatelessWidget {
  /// Creates the picture for [album].
  const AlbumCover({
    required this.album,
    required this.size,
    required this.fallback,
    this.coverBuilder,
    super.key,
  });

  /// The album whose cover this is.
  final AlbumItem album;

  /// The width and height of the cover, a square.
  final double size;

  /// What shows in place of a cover: usually the album's glyph. It keeps its
  /// own size.
  final Widget fallback;

  /// Builds the cover photo of an album with an [AlbumItem.coverId], filling
  /// the square. Null shows [fallback] for every album.
  final Widget Function(BuildContext context, AlbumItem album)? coverBuilder;

  @override
  Widget build(BuildContext context) {
    final coverBuilder = this.coverBuilder;
    if (coverBuilder == null || album.coverId == null) return fallback;
    return ClipRRect(
      key: ValueKey('album_cover_${album.id}'),
      borderRadius: BorderRadius.circular(QuarkTokens.of(context).radiusSm),
      child: SizedBox.square(
        dimension: size,
        child: coverBuilder(context, album),
      ),
    );
  }
}
