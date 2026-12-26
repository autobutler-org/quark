import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../models/chat_channel_area_item.dart';
import '../theme/quark_tokens.dart';

/// Lists a household's chat channel areas (#3560) for a channel manager to
/// create, rename, move up or down, and delete.
///
/// Deleting an area never deletes any channel; the caller confirms deletion
/// before calling back, and channels in a deleted area move back to the main
/// ungrouped list.
///
/// Key prefixes: `chat_areas_create` on the create button,
/// `chat_areas_error` on an inline error, `chat_area_manage_row_<id>` on each
/// row, `chat_area_move_up_<id>`, `chat_area_move_down_<id>`,
/// `chat_area_rename_<id>`, and `chat_area_delete_<id>` on each row's actions.
///
/// ```dart
/// QuarkManageAreasList(
///   areas: areas,
///   onCreate: openCreateDialog,
///   onRename: openRenameDialog,
///   onMoveUp: moveAreaUp,
///   onMoveDown: moveAreaDown,
///   onDelete: confirmDeleteArea,
/// );
/// ```
class QuarkManageAreasList extends StatelessWidget {
  /// Creates the management view for [areas].
  const QuarkManageAreasList({
    required this.areas,
    this.onCreate,
    this.onRename,
    this.onMoveUp,
    this.onMoveDown,
    this.onDelete,
    this.isBusy = false,
    this.error,
    super.key,
  });

  /// The household's areas in display order.
  final List<ChatChannelAreaItem> areas;

  /// Opens the dialog to create a new area.
  final VoidCallback? onCreate;

  /// Opens the dialog to rename the given area.
  final ValueChanged<ChatChannelAreaItem>? onRename;

  /// Moves the area with the given id one place up.
  final ValueChanged<String>? onMoveUp;

  /// Moves the area with the given id one place down.
  final ValueChanged<String>? onMoveDown;

  /// Confirms and deletes the given area.
  final ValueChanged<ChatChannelAreaItem>? onDelete;

  /// Disables row actions while a change is saving.
  final bool isBusy;

  /// Optional sentence explaining why the last change failed.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          spacing: tokens.spacingSm,
          children: [
            Expanded(
              child: Text(
                'Group channels into household areas like Home, Kids, or '
                'Projects. Areas only organize the list and never change who '
                'can open a channel.',
                style: TextStyle(
                  color: tokens.secondaryForeground,
                  fontSize: 13,
                ),
              ),
            ),
            FilledButton.icon(
              key: const ValueKey('chat_areas_create'),
              onPressed: isBusy ? null : onCreate,
              icon: const Icon(QuarkIcons.add, size: 18),
              label: const Text('New area'),
            ),
          ],
        ),
        if (error != null) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            error,
            key: const ValueKey('chat_areas_error'),
            style: TextStyle(color: tokens.error, fontSize: 13),
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        if (areas.isEmpty)
          const EmptyStateWidget(
            icon: QuarkIcons.arrange,
            headline: 'No areas yet',
            subtext:
                'Add an area to group channels in the sidebar. General always '
                'stays at the top.',
          )
        else
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.background,
              border: Border.all(color: tokens.border),
              borderRadius: BorderRadius.circular(tokens.radiusMd),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < areas.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: tokens.border),
                  _AreaManageRow(
                    area: areas[i],
                    isFirst: i == 0,
                    isLast: i == areas.length - 1,
                    isBusy: isBusy,
                    onMoveUp: onMoveUp,
                    onMoveDown: onMoveDown,
                    onRename: onRename,
                    onDelete: onDelete,
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _AreaManageRow extends StatelessWidget {
  const _AreaManageRow({
    required this.area,
    required this.isFirst,
    required this.isLast,
    required this.isBusy,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onRename,
    required this.onDelete,
  });

  final ChatChannelAreaItem area;
  final bool isFirst;
  final bool isLast;
  final bool isBusy;
  final ValueChanged<String>? onMoveUp;
  final ValueChanged<String>? onMoveDown;
  final ValueChanged<ChatChannelAreaItem>? onRename;
  final ValueChanged<ChatChannelAreaItem>? onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onMoveUp = this.onMoveUp;
    final onMoveDown = this.onMoveDown;
    final onRename = this.onRename;
    final onDelete = this.onDelete;

    return Padding(
      key: ValueKey('chat_area_manage_row_${area.id}'),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              area.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: tokens.foreground,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          IconButton(
            key: ValueKey('chat_area_move_up_${area.id}'),
            tooltip: 'Move up',
            icon: const Icon(QuarkIcons.arrow_upward_rounded, size: 18),
            color: tokens.secondaryForeground,
            onPressed: isBusy || isFirst || onMoveUp == null
                ? null
                : () => onMoveUp(area.id),
          ),
          IconButton(
            key: ValueKey('chat_area_move_down_${area.id}'),
            tooltip: 'Move down',
            icon: const Icon(QuarkIcons.arrow_downward_rounded, size: 18),
            color: tokens.secondaryForeground,
            onPressed: isBusy || isLast || onMoveDown == null
                ? null
                : () => onMoveDown(area.id),
          ),
          IconButton(
            key: ValueKey('chat_area_rename_${area.id}'),
            tooltip: 'Rename',
            icon: const Icon(QuarkIcons.edit_outlined, size: 18),
            color: tokens.secondaryForeground,
            onPressed: isBusy || onRename == null ? null : () => onRename(area),
          ),
          IconButton(
            key: ValueKey('chat_area_delete_${area.id}'),
            tooltip: 'Delete',
            icon: const Icon(QuarkIcons.delete_outline, size: 18),
            color: tokens.error,
            onPressed: isBusy || onDelete == null ? null : () => onDelete(area),
          ),
        ],
      ),
    );
  }
}
