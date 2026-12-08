import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_menu_label.dart';

/// The `+` in the albums header. With only [onCreateAlbum] it makes an album
/// straight away; given [onCreateCollection] too, it opens a menu choosing an
/// album or a rule-based collection, so the header keeps one create button
/// in a narrow sidebar.
///
/// Key prefixes: `album_create` on the button, and `album_create_album` and
/// `album_create_collection` on the menu's rows.
class AlbumSidebarCreateButton extends StatelessWidget {
  /// Creates the button.
  const AlbumSidebarCreateButton({
    required this.onCreateAlbum,
    this.onCreateCollection,
    super.key,
  });

  /// Makes a new album.
  final VoidCallback onCreateAlbum;

  /// Makes a new collection. Null makes the button a plain "New album".
  final VoidCallback? onCreateCollection;

  @override
  Widget build(BuildContext context) {
    final onCreateCollection = this.onCreateCollection;
    IconButton button(String tooltip, VoidCallback onPressed) => IconButton(
      key: const ValueKey('album_create'),
      icon: const Icon(QuarkIcons.add, size: 16),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
      tooltip: tooltip,
      onPressed: onPressed,
    );
    if (onCreateCollection == null) return button('New album', onCreateAlbum);
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('album_create_album'),
          onPressed: onCreateAlbum,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.create_new_folder_outlined),
            label: const Text('New album'),
          ),
        ),
        MenuItemButton(
          key: const ValueKey('album_create_collection'),
          onPressed: onCreateCollection,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.filter_active),
            label: const Text('New collection'),
          ),
        ),
      ],
      builder: (context, controller, _) => button(
        'New album or collection',
        () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
