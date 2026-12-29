import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/album_item.dart';
import '../../models/photo_carry.dart';
import '../../theme/quark_tokens.dart';
import '../album_tree_tile/album_drop_target.dart';
import 'album_sidebar_name_field.dart';

/// The row at the top of an `AlbumSidebar` that makes an album out of the
/// photos dropped on it, and then holds its name to type over (#5876).
///
/// Key prefixes: `album_sidebar_new_album` on the row.
class AlbumSidebarNewAlbum extends StatelessWidget {
  /// Creates the row: a place to drop, or [album]'s name once there is one.
  const AlbumSidebarNewAlbum({
    required this.album,
    required this.onDropped,
    required this.onNamed,
    this.nameProblem,
    super.key,
  });

  /// The album just made, waiting for its name. Null while photos are still
  /// being carried.
  final AlbumItem? album;

  /// Called with the photos dropped on the row.
  final ValueChanged<PhotoCarry> onDropped;

  /// Called with the name to keep, the one it has when nothing was typed.
  final ValueChanged<String> onNamed;

  /// Why the album cannot have a name, or null when it can.
  final String? Function(String name)? nameProblem;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final album = this.album;
    return AlbumDropTarget(
      isCarrying: album == null,
      canTake: album == null,
      onDropped: onDropped,
      child: Container(
        key: const ValueKey('album_sidebar_new_album'),
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        padding: EdgeInsets.only(right: tokens.spacingSm),
        child: Row(
          children: [
            // Lines up with the album rows, past their chevron gutter.
            const SizedBox(width: kMinInteractiveDimension),
            Icon(
              album == null ? QuarkIcons.add : QuarkIcons.photo_album_outlined,
              size: 16,
              color: tokens.primary,
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: album == null
                  ? const Text(
                      'New album',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    )
                  : AlbumSidebarNameField(
                      key: ValueKey(album.id),
                      name: album.name,
                      problem: nameProblem,
                      onDone: onNamed,
                    ),
            ),
            if (album != null && album.itemCount > 0) ...[
              SizedBox(width: tokens.spacingSm),
              Text(
                '${album.itemCount}',
                style: TextStyle(fontSize: 11, color: tokens.mutedForeground),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
