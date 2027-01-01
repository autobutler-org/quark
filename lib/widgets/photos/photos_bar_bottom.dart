import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Photos page's second bar row: what the grid shows on the left, then
/// the page's [pinnedActions] (Upload and Search) and the page's tools on the
/// right (#2576). The pinned ones stay in the row at every width, which is
/// what leaves the top bar room for the page name on a phone.
///
/// Duplicates used to be a copy icon in the top row whose only name was a
/// hover tooltip, which a touch screen never shows. Here it is a chip reading
/// "Duplicates", and below [collapseBreakpoint] a menu labeled "Tools"
/// holding it, so the word is on screen at every width.
///
/// On a phone the library sidebar is not on screen (#4149), so the page
/// passes [onPickLibrary] and [onGridSize]. The title becomes a chip that
/// opens the library picker, and "Grid size" joins the tools. Without them
/// the title is plain text, as on a wide window, where the sidebar carries
/// both.
///
/// A phone uploads from a + button rather than the Upload chip (#4150), so
/// the page passes [onUploadToDevice] there and "Upload to a device" joins
/// the tools: the chip's second half, which picks the drive.
///
/// Locations (#3557) sits beside Duplicates, chip and menu item alike, and
/// opens the library on a map.
///
/// [onStorage] adds "Storage", which shows where the photo and video space
/// went and the biggest items (#4189).
///
/// [onExport] adds "Export", which copies albums or the whole library out of
/// Quark as plain files (#3501).
///
/// [onTrash] adds "Trash", the Quark's deleted files, which the drawer no
/// longer lists (#4153).
///
/// [onFilter] adds "Filter", which narrows the grid to favorites and tags
/// (#3567). A phone's bar holds only two actions, so the page passes it there
/// and keeps it in the top bar on a wider screen.
///
/// [onSlideshow] adds "Slideshow", which plays what the grid shows (#4179).
/// A phone's bar has no room for it beside Sort and Select, so it sits here
/// with the tools. [onCast] adds "Cast", which shows it on a TV (#4191), and
/// is passed on a phone as Slideshow is.
///
/// Key prefixes: `photos_library_picker` on the title chip,
/// `photos_duplicates`, `photos_locations`, `photos_backup`,
/// `photos_storage`, `photos_export`, `photos_trash`, `photos_slideshow`,
/// `photos_cast`, `photos_filter` and `photos_grid_size` on the tool chips,
/// `app_bar_bottom_menu` on the menu, and `photos_menu_duplicates`,
/// `photos_menu_locations`,
/// `photos_menu_backup`, `photos_menu_storage`, `photos_menu_export`,
/// `photos_menu_trash`, `photos_menu_slideshow`, `photos_menu_cast`,
/// `photos_menu_filter`,
/// `photos_menu_grid_size` and `photos_menu_upload_to_device` on its items.
class PhotosBarBottom extends StatelessWidget implements PreferredSizeWidget {
  /// Creates the row reading [title].
  const PhotosBarBottom({
    required this.title,
    this.onDuplicates,
    this.onBackup,
    this.onStorage,
    this.onExport,
    this.onTrash,
    this.onSlideshow,
    this.onCast,
    this.onFilter,
    this.filterActive = false,
    this.onLocations,
    this.onPickLibrary,
    this.onGridSize,
    this.onUploadToDevice,
    this.pinnedActions = const [],
    super.key,
  });

  /// What the grid shows, such as "Library" or an album's name.
  final String title;

  /// Opens the duplicates review. Null leaves Duplicates out, for a library
  /// the Quark does not hold, such as Demo mode's.
  final VoidCallback? onDuplicates;

  /// Opens the backup check: which devices' photos are safely on the Quark.
  /// Null leaves Backup out, for a library the Quark does not hold.
  final VoidCallback? onBackup;

  /// Opens the storage view. Null leaves Storage out, for a library the
  /// Quark does not hold, such as Demo mode's.
  final VoidCallback? onStorage;

  /// Opens the export dialog. Null leaves Export out, for a library the
  /// Quark does not hold, such as Demo mode's.
  final VoidCallback? onExport;

  /// Opens the trash. Null leaves Trash out, for a library the Quark does not
  /// hold, such as Demo mode's.
  final VoidCallback? onTrash;

  /// Plays what the grid shows as a slideshow. Null leaves Slideshow out.
  final VoidCallback? onSlideshow;

  /// Shows what the grid shows on a TV. Null leaves Cast out.
  final VoidCallback? onCast;

  /// Opens the filter: favorites and tags. Null leaves "Filter" out.
  final VoidCallback? onFilter;

  /// Whether a filter narrows the grid, which shows [onFilter]'s chip
  /// selected.
  final bool filterActive;

  /// Opens the Locations view, the library on a map (#3557). Null leaves
  /// Locations out: Demo mode, or the photo map turned off in Settings.
  final VoidCallback? onLocations;

  /// Opens the library picker: All photos, the categories and the albums.
  /// Null renders [title] as plain text.
  final VoidCallback? onPickLibrary;

  /// Opens the grid-size control. Null leaves "Grid size" out.
  final VoidCallback? onGridSize;

  /// Uploads after asking which device to write to. Null leaves "Upload to
  /// a device" out.
  final VoidCallback? onUploadToDevice;

  /// Bar buttons shown beside the tools, or beside their menu, at every
  /// width.
  final List<Widget> pinnedActions;

  static const _duplicatesTooltip = 'Find photos saved more than once';
  static const _backupTooltip =
      "Check which devices' photos are safely on the Quark";
  static const _storageTooltip = 'See what takes the most space';
  static const _exportTooltip = 'Copy albums or the library out as files';
  static const _locationsTooltip = 'See where your photos were taken';
  static const _trashTooltip = 'See deleted files and get them back';

  /// The width below which the tool chips fold into the Tools menu. With six
  /// tool chips beside Upload and Search, the default `860pt` breakpoint
  /// squeezes the title at `951pt` (#6046).
  static const double collapseBreakpoint = 1100;

  @override
  Size get preferredSize => const Size.fromHeight(QuarkAppBarBottom.height);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onDuplicates = this.onDuplicates;
    final onBackup = this.onBackup;
    final onStorage = this.onStorage;
    final onExport = this.onExport;
    final onTrash = this.onTrash;
    final onSlideshow = this.onSlideshow;
    final onCast = this.onCast;
    final onFilter = this.onFilter;
    final onLocations = this.onLocations;
    final onPickLibrary = this.onPickLibrary;
    final onGridSize = this.onGridSize;
    final onUploadToDevice = this.onUploadToDevice;
    return QuarkAppBarBottom(
      collapseBelow: collapseBreakpoint,
      lead: Align(
        alignment: Alignment.centerLeft,
        child: onPickLibrary == null
            ? Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(color: tokens.foreground),
              )
            : QuarkBarChip(
                key: const ValueKey('photos_library_picker'),
                icon: QuarkIcons.photo_library,
                label: title,
                tooltip: 'Choose an album',
                keepLabel: true,
                onPressed: onPickLibrary,
              ),
      ),
      pinnedActions: pinnedActions,
      actions: [
        if (onSlideshow != null)
          QuarkBarChip(
            key: const ValueKey('photos_slideshow'),
            icon: QuarkIcons.play_arrow,
            label: 'Slideshow',
            keepLabel: true,
            onPressed: onSlideshow,
          ),
        if (onCast != null)
          QuarkBarChip(
            key: const ValueKey('photos_cast'),
            icon: QuarkIcons.cast,
            label: 'Cast',
            tooltip: 'Cast to a TV',
            keepLabel: true,
            onPressed: onCast,
          ),
        if (onFilter != null)
          QuarkBarIconButton(
            key: const ValueKey('photos_filter'),
            icon: QuarkIcons.filter,
            tooltip: 'Filter',
            selected: filterActive,
            onPressed: onFilter,
          ),
        if (onGridSize != null)
          QuarkBarIconButton(
            key: const ValueKey('photos_grid_size'),
            icon: QuarkIcons.grid_view,
            tooltip: 'Grid size',
            onPressed: onGridSize,
          ),
        if (onDuplicates != null)
          QuarkBarChip(
            key: const ValueKey('photos_duplicates'),
            icon: QuarkIcons.content_copy,
            label: 'Duplicates',
            tooltip: _duplicatesTooltip,
            keepLabel: true,
            onPressed: onDuplicates,
          ),
        if (onLocations != null)
          QuarkBarChip(
            key: const ValueKey('photos_locations'),
            icon: QuarkIcons.map,
            label: 'Locations',
            tooltip: _locationsTooltip,
            keepLabel: true,
            onPressed: onLocations,
          ),
        if (onBackup != null)
          QuarkBarChip(
            key: const ValueKey('photos_backup'),
            icon: QuarkIcons.verified_outlined,
            label: 'Backup',
            tooltip: _backupTooltip,
            keepLabel: true,
            onPressed: onBackup,
          ),
        if (onStorage != null)
          QuarkBarChip(
            key: const ValueKey('photos_storage'),
            icon: QuarkIcons.storage,
            label: 'Storage',
            tooltip: _storageTooltip,
            keepLabel: true,
            onPressed: onStorage,
          ),
        if (onExport != null)
          QuarkBarChip(
            key: const ValueKey('photos_export'),
            icon: QuarkIcons.download_outlined,
            label: 'Export',
            tooltip: _exportTooltip,
            keepLabel: true,
            onPressed: onExport,
          ),
        if (onTrash != null)
          QuarkBarChip(
            key: const ValueKey('photos_trash'),
            icon: QuarkIcons.delete_outline,
            label: 'Trash',
            tooltip: _trashTooltip,
            keepLabel: true,
            onPressed: onTrash,
          ),
      ],
      menuLabel: 'Tools',
      menuChildren: [
        if (onSlideshow != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_slideshow'),
            onPressed: onSlideshow,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.play_arrow),
              label: const Text('Slideshow'),
            ),
          ),
        if (onCast != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_cast'),
            onPressed: onCast,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.cast),
              label: const Text('Cast'),
            ),
          ),
        if (onFilter != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_filter'),
            onPressed: onFilter,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.filter),
              label: const Text('Filter'),
            ),
          ),
        if (onUploadToDevice != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_upload_to_device'),
            onPressed: onUploadToDevice,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.upload_rounded),
              label: const Text('Upload to a device'),
            ),
          ),
        if (onGridSize != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_grid_size'),
            onPressed: onGridSize,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.grid_view),
              label: const Text('Grid size'),
            ),
          ),
        if (onDuplicates != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_duplicates'),
            onPressed: onDuplicates,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.content_copy),
              label: const Text('Duplicates'),
            ),
          ),
        if (onLocations != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_locations'),
            onPressed: onLocations,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.map),
              label: const Text('Locations'),
            ),
          ),
        if (onBackup != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_backup'),
            onPressed: onBackup,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.verified_outlined),
              label: const Text('Backup check'),
            ),
          ),
        if (onStorage != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_storage'),
            onPressed: onStorage,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.storage),
              label: const Text('Storage'),
            ),
          ),
        if (onExport != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_export'),
            onPressed: onExport,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.download_outlined),
              label: const Text('Export'),
            ),
          ),
        if (onTrash != null)
          MenuItemButton(
            key: const ValueKey('photos_menu_trash'),
            onPressed: onTrash,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.delete_outline),
              label: const Text('Trash'),
            ),
          ),
      ],
    );
  }
}
