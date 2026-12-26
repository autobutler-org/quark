import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/chat_channel_resource_item.dart';
import '../../theme/quark_tokens.dart';
import '../quark_channel_resource_list.dart';

/// One row in `QuarkChannelResourceList`: kind icon, decrypted title (or
/// `waitingText` when waiting for the channel key), kind and added-by
/// attribution, optional unverified or unavailable note, tap to open, and an
/// optional non-destructive remove button for channel managers.
///
/// A part of `QuarkChannelResourceList`, tested through it. Keys:
/// `channel_resource_row_<id>` on the row,
/// `channel_resource_unavailable_<id>` on the unavailable note, and
/// `channel_resource_remove_<id>` on its remove button.
class ChannelResourceRow extends StatelessWidget {
  /// Creates the row for [item].
  const ChannelResourceRow({
    required this.item,
    this.onTap,
    this.onRemove,
    super.key,
  });

  /// The channel resource to render.
  final ChatChannelResourceItem item;

  /// Opens the underlying file, folder, or album; null disables tapping.
  final VoidCallback? onTap;

  /// Removes the resource from the channel without changing the underlying
  /// item; null hides the remove button.
  final VoidCallback? onRemove;

  static IconData _iconFor(ChatChannelResourceItem item) {
    if (item.isLocked) return QuarkIcons.lock_outline;
    return switch (item.kind) {
      ChatChannelResourceKind.doc => QuarkIcons.edit_document,
      ChatChannelResourceKind.sheet => QuarkIcons.table_chart,
      ChatChannelResourceKind.folder => QuarkIcons.folder,
      ChatChannelResourceKind.file => QuarkIcons.insert_drive_file_outlined,
      ChatChannelResourceKind.album => QuarkIcons.photo_album_outlined,
      ChatChannelResourceKind.locked => QuarkIcons.lock_outline,
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final locked = item.isLocked || item.kind == ChatChannelResourceKind.locked;
    final onRemove = this.onRemove;
    final subtitleText = !locked && item.isUnverified
        ? '${item.subtitle} · ${QuarkChannelResourceList.unverifiedText}'
        : item.subtitle;

    return ListTile(
      leading: Icon(
        _iconFor(item),
        color: locked || item.isUnavailable
            ? tokens.mutedForeground
            : tokens.primary,
        size: 20,
      ),
      title: Text(
        locked ? QuarkChannelResourceList.waitingText : item.label,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: locked || item.isUnavailable
              ? tokens.mutedForeground
              : tokens.foreground,
          fontStyle: locked ? FontStyle.italic : null,
          fontWeight: locked ? FontWeight.w400 : FontWeight.w500,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (subtitleText.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingXs / 2),
              child: Text(
                subtitleText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
              ),
            ),
          if (item.isUnavailable)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingXs / 2),
              child: Text(
                QuarkChannelResourceList.unavailableText,
                key: ValueKey('channel_resource_unavailable_${item.id}'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: tokens.warning, fontSize: 12),
              ),
            ),
        ],
      ),
      trailing: onRemove == null
          ? null
          : IconButton(
              key: ValueKey('channel_resource_remove_${item.id}'),
              tooltip: QuarkChannelResourceList.removeTooltip,
              icon: Icon(QuarkIcons.close, color: tokens.mutedForeground),
              onPressed: onRemove,
            ),
      onTap: locked ? null : onTap,
    );
  }
}
