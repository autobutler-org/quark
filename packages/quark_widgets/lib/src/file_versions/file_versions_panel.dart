import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/quark_bar_chip.dart';
import '../layout/refresh_icon_button.dart';
import '../models/file_version_item.dart';
import '../theme/quark_tokens.dart';
import 'file_versions_panel/file_version_tile.dart';
import 'file_versions_panel/version_compare_bar.dart';

/// The saved versions of one file, newest first, each with Preview, Compare
/// and Restore actions and, on a named version, Delete. A "Name current
/// version" chip above the list saves what the file holds now under a name,
/// and when at least two versions exist a "Compare two versions" chip lets
/// the user pick any two saved versions to compare against each other.
/// [usageLabel], when set, says how much space the versions take.
///
/// It never loads: the caller hands it [versions], [isLoading] and [error],
/// and decides what a tap does. With nothing to show yet, [isLoading] draws a
/// loader; once there are rows they stay on screen through a refresh. [error]
/// and [notice] are sentences the caller wrote, shown above the list. While
/// [busyId] names a version, that row shows a loader and every other row's
/// buttons, and the chips, are dimmed, so two restores cannot overlap. When
/// [compareSelectedIds] is non-null, a bar replaces the chips and each row
/// shows a checkbox until two versions are picked. The panel does not scroll;
/// show it in a `QuarkSheet`, which does.
///
/// Key prefixes: `file_versions_panel` on the panel,
/// `file_versions_save_named` and `file_versions_compare_two` on the chips,
/// `version_compare_bar`, `file_versions_compare_cancel` and
/// `file_versions_compare_confirm` on the compare-two bar,
/// `file_version_tile_<id>` on each row, `file_version_preview_<id>`,
/// `file_version_compare_<id>`, `file_version_restore_<id>`,
/// `file_version_delete_<id>` and `file_version_select_<id>` on a row's
/// controls, `file_versions_usage` on the space line. The refresh button keeps
/// `RefreshIconButton`'s `refresh_button`.
///
/// ```dart
/// FileVersionsPanel(
///   versions: controller.items,
///   usageLabel: controller.usageLabel,
///   isLoading: !controller.hasLoaded,
///   error: loadError,
///   busyId: controller.busyId,
///   compareSelectedIds: selectedIds,
///   onPreview: (id) => preview(id),
///   onCompare: (id) => compare(id),
///   onToggleCompareMode: toggleCompareMode,
///   onToggleCompareVersion: toggleCompareVersion,
///   onCompareSelected: compareSelected,
///   onRestore: (id) => confirmAndRestore(id),
///   onDelete: (id) => confirmAndDelete(id),
///   onSaveNamed: promptAndSave,
///   onRefresh: manualRefresh,
///   isRefreshing: isRefreshing,
/// )
/// ```
class FileVersionsPanel extends StatelessWidget {
  /// Creates the panel over [versions].
  const FileVersionsPanel({
    required this.versions,
    this.usageLabel,
    this.isLoading = false,
    this.error,
    this.notice,
    this.busyId,
    this.compareSelectedIds,
    this.onPreview,
    this.onCompare,
    this.onToggleCompareMode,
    this.onToggleCompareVersion,
    this.onCompareSelected,
    this.onRestore,
    this.onDelete,
    this.onSaveNamed,
    this.onRefresh,
    this.isRefreshing = false,
    super.key,
  });

  /// The versions, rendered in the order they are given.
  final List<FileVersionItem> versions;

  /// The space the versions take, already formatted: `1.2 MB`. Shown as
  /// "These versions use 1.2 MB." while there are [versions]; null says
  /// nothing.
  final String? usageLabel;

  /// Whether the first load is still out. Ignored once there are [versions].
  final bool isLoading;

  /// What went wrong, as a sentence the caller wrote. Null for nothing.
  final String? error;

  /// What just went right, such as a finished restore. Null for nothing.
  final String? notice;

  /// The [FileVersionItem.id] being restored or fetched, null when idle.
  final String? busyId;

  /// The version ids currently picked to compare against each other, or null
  /// when not in compare-two mode.
  final Set<String>? compareSelectedIds;

  /// Called with a version's id when its Preview button is tapped. Null dims
  /// every Preview button.
  final ValueChanged<String>? onPreview;

  /// Called with a version's id when its Restore button is tapped. The panel
  /// does not ask first; the caller does. Null dims every Restore button.
  final ValueChanged<String>? onRestore;

  /// Called with a version's id when its Compare button is tapped. Null dims
  /// every Compare button.
  final ValueChanged<String>? onCompare;

  /// Called when "Compare two versions" or Cancel in compare-two mode is
  /// tapped. Null leaves the "Compare two versions" chip out.
  final VoidCallback? onToggleCompareMode;

  /// Called with a version's id when its row or checkbox is tapped in
  /// compare-two mode.
  final ValueChanged<String>? onToggleCompareVersion;

  /// Called when Compare is tapped in compare-two mode with two versions
  /// picked.
  final VoidCallback? onCompareSelected;

  /// Called with a named version's id when its Delete button is tapped. The
  /// panel does not ask first; the caller does. Null dims every Delete button.
  final ValueChanged<String>? onDelete;

  /// Called when the "Name current version" chip is tapped. The caller asks
  /// for the name. Null leaves the chip out.
  final VoidCallback? onSaveNamed;

  /// Called when the refresh button is tapped. Null leaves the button out.
  final VoidCallback? onRefresh;

  /// Whether a refresh is in flight, shown on the refresh button.
  final bool isRefreshing;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final error = this.error;
    final notice = this.notice;
    final onPreview = this.onPreview;
    final onCompare = this.onCompare;
    final onToggleCompareMode = this.onToggleCompareMode;
    final onToggleCompareVersion = this.onToggleCompareVersion;
    final onCompareSelected = this.onCompareSelected;
    final onRestore = this.onRestore;
    final onDelete = this.onDelete;
    final onSaveNamed = this.onSaveNamed;
    final onRefresh = this.onRefresh;
    final usageLabel = this.usageLabel;
    final compareSelectedIds = this.compareSelectedIds;
    final idle = busyId == null;
    final canOfferCompareTwo =
        onToggleCompareMode != null && versions.length >= 2;
    final comparingTwo = compareSelectedIds != null;
    final selectedCount = comparingTwo
        ? versions.where((v) => compareSelectedIds.contains(v.id)).length
        : 0;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: tokens.secondaryForeground,
    );

    return Column(
      key: const ValueKey('file_versions_panel'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Restoring a version saves the current one first.',
                style: muted,
              ),
            ),
            if (onRefresh != null)
              RefreshIconButton(
                onPressed: onRefresh,
                isRefreshing: isRefreshing,
              ),
          ],
        ),
        if (usageLabel != null && versions.isNotEmpty)
          Text(
            'These versions use $usageLabel.',
            key: const ValueKey('file_versions_usage'),
            style: muted,
          ),
        if (comparingTwo)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: VersionCompareBar(
              selectedCount: selectedCount,
              isBusy: !idle,
              onCompare: onCompareSelected,
              onCancel: onToggleCompareMode,
            ),
          )
        else if (onSaveNamed != null || canOfferCompareTwo)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                if (onSaveNamed != null)
                  QuarkBarChip(
                    key: const ValueKey('file_versions_save_named'),
                    icon: QuarkIcons.new_label_outlined,
                    label: 'Name current version',
                    tooltip: 'Save what the file holds now under a name',
                    keepLabel: true,
                    onPressed: idle ? onSaveNamed : null,
                  ),
                if (canOfferCompareTwo)
                  QuarkBarChip(
                    key: const ValueKey('file_versions_compare_two'),
                    icon: QuarkIcons.compare,
                    label: 'Compare two versions',
                    tooltip: 'Pick two saved versions to compare',
                    keepLabel: true,
                    onPressed: idle ? onToggleCompareMode : null,
                  ),
              ],
            ),
          ),
        if (error != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Semantics(
              liveRegion: true,
              child: Text(error, style: TextStyle(color: tokens.error)),
            ),
          ),
        if (notice != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Semantics(
              liveRegion: true,
              child: Text(notice, style: TextStyle(color: tokens.success)),
            ),
          ),
        SizedBox(height: tokens.spacingSm),
        if (versions.isNotEmpty)
          for (final version in versions)
            FileVersionTile(
              version: version,
              isBusy: version.id == busyId,
              isSelected: comparingTwo
                  ? compareSelectedIds.contains(version.id)
                  : null,
              onToggleSelect:
                  comparingTwo &&
                      idle &&
                      onToggleCompareVersion != null &&
                      (compareSelectedIds.contains(version.id) ||
                          selectedCount < 2)
                  ? () => onToggleCompareVersion(version.id)
                  : null,
              onPreview: idle && onPreview != null
                  ? () => onPreview(version.id)
                  : null,
              onCompare: idle && onCompare != null
                  ? () => onCompare(version.id)
                  : null,
              onRestore: idle && onRestore != null
                  ? () => onRestore(version.id)
                  : null,
              onDelete: idle && onDelete != null
                  ? () => onDelete(version.id)
                  : null,
            )
        else if (isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else if (error == null)
          Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.spacingLg),
            child: Text(
              'No earlier versions yet. One is saved each time this file '
              'changes.',
              textAlign: TextAlign.center,
              style: muted,
            ),
          ),
      ],
    );
  }
}
