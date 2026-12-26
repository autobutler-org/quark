import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../models/chat_channel_resource_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_channel_resource_list/channel_resource_row.dart';

/// A channel's standing links to household items (#5538) — docs, sheets,
/// folders, files, and photo albums — most recently attached first, capped at
/// [maxResources] (25 by default).
///
/// Each row shows its kind icon, decrypted title (or [waitingText] while the
/// signed-in member is waiting for the channel key version), added-by and kind
/// subtitle, and an unavailable notice ([unavailableText]) when an open-time
/// permission check finds the item inaccessible or moved. Tapping a row calls
/// [onSelect]; when [canManage] is true, an **Attach resource** action sits at
/// the top, each row offers a remove button, and a calm footer explains that
/// removing a link leaves the underlying file or album untouched.
///
/// When the channel reaches [maxResources] (`25 / 25`), a notice banner
/// explains that one resource must be removed before attaching another.
///
/// The list fills its parent and scrolls on its own, suitable for a sheet or
/// side pane. Nothing animates.
///
/// Key prefixes: `channel_resources_attach` on the attach button,
/// `channel_resource_row_<id>` on each row, `channel_resource_remove_<id>` on
/// its remove button, `channel_resource_unavailable_<id>` on an unavailable
/// note, `channel_resources_count` on the count line,
/// `channel_resources_capacity_notice` on the capacity banner,
/// `channel_resources_footer_hint` on the non-destructive manager hint,
/// `channel_resources_loading` on the loader, `channel_resources_error` on the
/// error, and `channel_resources_empty` on the empty state.
///
/// ```dart
/// QuarkChannelResourceList(
///   resources: controller.items,
///   canManage: canManage,
///   onAttach: openAttachPicker,
///   onSelect: openResource,
///   onRemove: controller.remove,
/// );
/// ```
class QuarkChannelResourceList extends StatelessWidget {
  /// Creates the list of [resources].
  const QuarkChannelResourceList({
    required this.resources,
    required this.onSelect,
    this.canManage = false,
    this.onAttach,
    this.onRemove,
    this.maxResources = defaultMaxResources,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The default per-channel resource limit.
  static const int defaultMaxResources = 25;

  /// The channel's standing resources, most recently attached first.
  final List<ChatChannelResourceItem> resources;

  /// Called when an unlocked row is tapped to open the underlying item.
  final ValueChanged<ChatChannelResourceItem> onSelect;

  /// Whether the signed-in member holds `manage_channel` (or admin rights) to
  /// attach and remove resources in this channel.
  final bool canManage;

  /// Opens the picker to attach an existing Quark file, folder, or album;
  /// shown only when [canManage] is true.
  final VoidCallback? onAttach;

  /// Called with a row's resource id when its remove button is tapped; shown
  /// only when [canManage] is true.
  final ValueChanged<String>? onRemove;

  /// Maximum standing resources allowed in the channel.
  final int maxResources;

  /// Whether the resource list is currently loading.
  final bool isLoading;

  /// User-facing sentence explaining why loading failed, composed by caller.
  final String? error;

  /// Label on the manager attach button.
  static const String attachLabel = 'Attach resource';

  /// Empty state headline.
  static const String emptyTitle = 'No channel resources yet';

  /// Empty state hint explaining what to attach.
  static const String emptyHint =
      'Attach household docs, sheets, folders, or photo albums to keep them '
      'one tap away.';

  /// Honest placeholder shown when the member does not yet hold the channel
  /// key version for a sealed resource.
  static const String waitingText = 'Waiting for the channel key';

  /// Badge text appended to the subtitle when a resource is unsigned or fails
  /// Ed25519 signature verification.
  static const String unverifiedText = 'Unverified';

  /// Inline note shown on a row whose target returned 403/404 at open time.
  static const String unavailableText =
      "Unavailable — you don't have access or it was moved";

  /// Non-destructive footer hint shown to managers.
  static const String nonDestructiveHint =
      'Removing a resource takes it off this channel without changing the '
      'file or album.';

  /// Notice banner shown when the channel holds [defaultMaxResources] items.
  static const String capacityNotice =
      'This channel has 25 resources (the maximum). Remove one to add another.';

  /// Formats the capacity notice for [maxResources].
  static String capacityText(int maxResources) =>
      'This channel has $maxResources resources (the maximum). Remove one to '
      'add another.';

  /// Tooltip on a row's remove button.
  static const String removeTooltip = 'Remove from channel';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onAttach = canManage ? this.onAttach : null;
    final onRemove = canManage ? this.onRemove : null;
    final atCapacity = resources.length >= maxResources && maxResources > 0;

    return ListView(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      children: [
        if (onAttach != null &&
            error == null &&
            !(resources.isEmpty && isLoading))
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingXs,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                key: const ValueKey('channel_resources_attach'),
                onPressed: atCapacity ? null : onAttach,
                icon: const Icon(QuarkIcons.add, size: 18),
                label: const Text(attachLabel),
              ),
            ),
          ),
        if (error != null)
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              error,
              key: const ValueKey('channel_resources_error'),
              style: TextStyle(color: tokens.error),
            ),
          )
        else if (resources.isEmpty && isLoading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: QuarkLoader(key: ValueKey('channel_resources_loading')),
            ),
          )
        else if (resources.isEmpty)
          const EmptyStateWidget(
            key: ValueKey('channel_resources_empty'),
            icon: QuarkIcons.link,
            headline: emptyTitle,
            subtext: emptyHint,
          )
        else ...[
          if (atCapacity)
            QuarkInfoNote(
              key: const ValueKey('channel_resources_capacity_notice'),
              text: capacityText(maxResources),
            )
          else
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingMd,
                vertical: tokens.spacingXs,
              ),
              child: Text(
                '${resources.length} of $maxResources attached',
                key: const ValueKey('channel_resources_count'),
                style: TextStyle(
                  color: tokens.mutedForeground,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          for (final item in resources)
            ChannelResourceRow(
              key: ValueKey('channel_resource_row_${item.id}'),
              item: item,
              onTap: () => onSelect(item),
              onRemove: onRemove == null ? null : () => onRemove(item.id),
            ),
        ],
        if (canManage && error == null && !(resources.isEmpty && isLoading))
          QuarkInfoNote(
            key: const ValueKey('channel_resources_footer_hint'),
            text: nonDestructiveHint,
          ),
      ],
    );
  }
}
