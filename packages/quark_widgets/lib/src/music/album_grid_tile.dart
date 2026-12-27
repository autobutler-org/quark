import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/show_quark_menu.dart';
import '../models/quark_menu_entry.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';

/// An album grid card with cover art and its compact library metadata.
///
/// The caller supplies cover art through [coverBuilder] and handles navigation
/// through [onTap], keeping image loading and routes outside this package.
///
/// With [onAddToPlaylist], [onEditInfo], or [editInfoDisabledReason] set,
/// right-clicking, long-pressing, or tapping the card's menu button opens a
/// context menu with "Add to playlist" and "Edit info".
///
/// Key prefixes: `music_album_<albumKey>` on the tappable card,
/// `music_album_menu_<albumKey>` on the menu button, and
/// `music_album_add_to_playlist_<albumKey>` and
/// `music_album_edit_info_<albumKey>` on its context menu entries.
///
/// ```dart
/// AlbumGridTile(
///   albumKey: album.key,
///   title: album.title,
///   albumArtist: album.artist,
///   trackCount: album.trackCount,
///   onTap: openAlbum,
///   onAddToPlaylist: openAddAlbumToPlaylist,
///   onEditInfo: editAlbumInfo,
/// );
/// ```
class AlbumGridTile extends StatelessWidget {
  /// Creates an album card identified by [albumKey].
  const AlbumGridTile({
    required this.albumKey,
    required this.title,
    required this.albumArtist,
    required this.trackCount,
    required this.onTap,
    this.year,
    this.coverBuilder,
    this.onAddToPlaylist,
    this.onEditInfo,
    this.editInfoDisabledReason,
    super.key,
  });

  /// The API's stable identity for the album.
  final String albumKey;

  /// The album title.
  final String title;

  /// The credited album artist.
  final String albumArtist;

  /// The release year, or null when the tags do not contain one.
  final int? year;

  /// The number of tracks grouped into the album.
  final int trackCount;

  /// Builds the album's cover. Null shows [MusicCoverArt]'s placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called with [albumKey] when the card is tapped.
  final ValueChanged<String> onTap;

  /// Called with [albumKey] from the card's context menu to add the album to a
  /// playlist. Null leaves "Add to playlist" out of the menu.
  final ValueChanged<String>? onAddToPlaylist;

  /// Called with [albumKey] when "Edit info" is picked from the context menu.
  /// Null leaves "Edit info" out unless [editInfoDisabledReason] is provided.
  final ValueChanged<String>? onEditInfo;

  /// Tooltip explaining why "Edit info" is disabled. Ignored when [onEditInfo]
  /// is non-null.
  final String? editInfoDisabledReason;

  List<QuarkMenuEntry> _menuEntries() {
    final onAddToPlaylist = this.onAddToPlaylist;
    final onEditInfo = this.onEditInfo;
    final disabledReason = editInfoDisabledReason;
    return [
      if (onAddToPlaylist != null)
        QuarkMenuEntry(
          key: ValueKey('music_album_add_to_playlist_$albumKey'),
          icon: QuarkIcons.queue_music,
          label: 'Add to playlist',
          onSelected: () => onAddToPlaylist(albumKey),
        ),
      if (onEditInfo != null || disabledReason != null)
        QuarkMenuEntry(
          key: ValueKey('music_album_edit_info_$albumKey'),
          icon: QuarkIcons.edit_outlined,
          label: 'Edit info',
          tooltip: onEditInfo == null ? disabledReason : null,
          onSelected: onEditInfo == null ? null : () => onEditInfo(albumKey),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final year = this.year;
    final byline = [
      albumArtist,
      if (year != null) '$year',
    ].where((part) => part.isNotEmpty).join(' · ');
    final radius = BorderRadius.circular(tokens.radiusLg);
    final entries = _menuEntries();
    final hasMenu = entries.isNotEmpty;

    void openMenu(Offset position) {
      showQuarkMenu(context, position: position, entries: entries);
    }

    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: hasMenu
          ? (details) => openMenu(details.globalPosition)
          : null,
      onSecondaryTapUp: hasMenu
          ? (details) => openMenu(details.globalPosition)
          : null,
      child: DecoratedBox(
        key: ValueKey('music_album_surface_$albumKey'),
        decoration: BoxDecoration(
          color: tokens.card,
          border: Border.all(color: tokens.border),
          borderRadius: radius,
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: radius,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: ValueKey('music_album_$albumKey'),
            borderRadius: radius,
            onTap: () => onTap(albumKey),
            child: Padding(
              padding: EdgeInsets.all(tokens.spacingSm),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MusicCoverArt(
                    semanticLabel: 'Cover for $title',
                    coverBuilder: coverBuilder,
                  ),
                  SizedBox(height: tokens.spacingSm),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (byline.isNotEmpty) ...[
                    SizedBox(height: tokens.spacingXs),
                    Text(
                      byline,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: tokens.mutedForeground),
                    ),
                  ],
                  SizedBox(height: tokens.spacingXs),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$trackCount ${trackCount == 1 ? 'track' : 'tracks'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: tokens.mutedForeground),
                        ),
                      ),
                      if (hasMenu)
                        Builder(
                          builder: (buttonContext) => IconButton(
                            key: ValueKey('music_album_menu_$albumKey'),
                            tooltip: 'More options',
                            padding: EdgeInsets.zero,
                            iconSize: 18,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            icon: Icon(
                              QuarkIcons.more_vert,
                              color: tokens.mutedForeground,
                            ),
                            onPressed: () =>
                                openMenu(quarkMenuAnchor(buttonContext)),
                          ),
                        ),
                    ],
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
