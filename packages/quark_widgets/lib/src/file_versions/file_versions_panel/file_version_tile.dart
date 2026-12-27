import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/file_version_item.dart';
import '../../theme/quark_tokens.dart';
import '../format_version_time.dart';

/// One row of a `FileVersionsPanel`: when the version was saved, what it is
/// called, its size and who saved it, with Preview, Compare and Restore
/// buttons, and a Delete button on a named version.
///
/// When [isSelected] is non-null, the row is in two-version compare selection
/// mode: a checkbox replaces the action buttons and tapping anywhere on the
/// row calls [onToggleSelect].
///
/// Each button's tooltip, which is also its accessible name, names the
/// version — "Restore Draft 3, 7:09 AM" — so a screen reader can tell the
/// rows apart.
///
/// A null [onPreview], [onCompare] or [onRestore] dims its button. Delete is
/// shown only on a named version, since automatic ones are removed by
/// retention, and a null [onDelete] dims it. While [isBusy] the buttons give
/// way to a loader, so a restore in flight reads as one.
///
/// Key prefixes: `file_version_tile_<id>` on the row,
/// `file_version_preview_<id>`, `file_version_compare_<id>`,
/// `file_version_restore_<id>`, `file_version_delete_<id>` and
/// `file_version_select_<id>` on its controls.
class FileVersionTile extends StatelessWidget {
  /// Creates the row for [version].
  const FileVersionTile({
    required this.version,
    this.isBusy = false,
    this.isSelected,
    this.onToggleSelect,
    this.onPreview,
    this.onCompare,
    this.onRestore,
    this.onDelete,
    super.key,
  });

  /// The version this row shows.
  final FileVersionItem version;

  /// Whether this version is being restored or fetched for a preview.
  final bool isBusy;

  /// Non-null while picking two versions to compare: true when this version is
  /// one of them. Null renders the normal action buttons.
  final bool? isSelected;

  /// Called when the row or its checkbox is tapped while [isSelected] is set.
  /// Null dims the checkbox and ignores taps.
  final VoidCallback? onToggleSelect;

  /// Called when Preview is tapped. Null dims the button.
  final VoidCallback? onPreview;

  /// Called when Compare is tapped. Null dims the button.
  final VoidCallback? onCompare;

  /// Called when Restore is tapped. Null dims the button.
  final VoidCallback? onRestore;

  /// Called when Delete is tapped on a named version. Null dims the button.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final selected = isSelected;
    final onToggleSelect = this.onToggleSelect;
    final detail = [
      if (version.label.isNotEmpty)
        version.label
      else
        version.isNamed ? 'Named' : 'Automatic',
      version.sizeLabel,
      if (version.author.isNotEmpty) version.author,
    ].join(' · ');
    final time = formatVersionTime(context, version.createdAt);
    final name = version.label.isNotEmpty
        ? '${version.label}, $time'
        : 'version from $time';

    final row = Padding(
      padding: EdgeInsets.symmetric(
        vertical: tokens.spacingXs,
        horizontal: selected == null ? 0 : tokens.spacingXs,
      ),
      child: Row(
        children: [
          Icon(
            version.isNamed
                ? QuarkIcons.label_outline
                : QuarkIcons.access_time_outlined,
            color: tokens.secondaryForeground,
          ),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  time,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge,
                ),
                Text(
                  detail,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
            ),
          ),
          if (selected != null)
            Checkbox(
              key: ValueKey('file_version_select_${version.id}'),
              value: selected,
              semanticLabel: 'Select $name',
              onChanged: onToggleSelect == null
                  ? null
                  : (_) => onToggleSelect(),
            )
          else if (isBusy)
            Padding(
              padding: EdgeInsets.all(tokens.spacingSm),
              child: const QuarkLoader(size: 20),
            )
          else ...[
            IconButton(
              key: ValueKey('file_version_preview_${version.id}'),
              tooltip: 'Preview $name',
              icon: const Icon(QuarkIcons.visibility),
              onPressed: onPreview,
            ),
            IconButton(
              key: ValueKey('file_version_compare_${version.id}'),
              tooltip: 'Compare $name with now',
              icon: const Icon(QuarkIcons.compare),
              onPressed: onCompare,
            ),
            IconButton(
              key: ValueKey('file_version_restore_${version.id}'),
              tooltip: 'Restore $name',
              icon: const Icon(QuarkIcons.restore),
              onPressed: onRestore,
            ),
            if (version.isNamed)
              IconButton(
                key: ValueKey('file_version_delete_${version.id}'),
                tooltip: 'Delete $name',
                icon: const Icon(QuarkIcons.delete_outline),
                onPressed: onDelete,
              ),
          ],
        ],
      ),
    );

    if (selected == null) {
      return KeyedSubtree(
        key: ValueKey('file_version_tile_${version.id}'),
        child: row,
      );
    }

    return Material(
      key: ValueKey('file_version_tile_${version.id}'),
      color: selected
          ? tokens.primary.withValues(alpha: 0.12)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(tokens.radiusSm),
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        onTap: onToggleSelect,
        child: row,
      ),
    );
  }
}
