import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../models/chat_pinned_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_pinned_message_list/pinned_message_row.dart';

/// A channel's shared pinned messages (#5498), most recently pinned first,
/// capped at [maxPins] (25 by default).
///
/// Each row shows the author and send date, the decrypted preview line (or
/// [waitingText] when the signed-in member is still waiting for a member to
/// grant the channel key), and `"Pinned by <name>"`. Tapping a row calls
/// [onOpen] to jump back to the original message in the channel; when
/// [canPin] is true and [onUnpin] is set, each row offers an unpin button.
///
/// When the channel reaches [maxPins] (`25 / 25`), a calm notice banner at the
/// top explains that one pin must be unpinned before adding another.
///
/// Loading, error and empty states are explicit: [isLoading] with no rows
/// shows a loader, [error] shows in place of the rows, and an empty list
/// invites pinning standing facts like Wi-Fi details, codes, or household
/// notes.
///
/// The list fills its parent and scrolls on its own, suitable for a sheet or
/// side pane. Nothing animates.
///
/// Key prefixes: `pinned_row_<messageId>` on each row,
/// `pinned_unpin_<messageId>` on its unpin button, `pinned_list_count` on the
/// count line, `pinned_list_capacity_notice` on the capacity banner,
/// `pinned_list_loading` on the loader, `pinned_list_error` on the error, and
/// `pinned_list_empty` on the empty state.
///
/// ```dart
/// QuarkPinnedMessageList(
///   pins: controller.items,
///   canPin: canPin,
///   isLoading: controller.isLoading,
///   onOpen: (item) => jumpToMessage(item.messageId),
///   onUnpin: controller.unpin,
/// );
/// ```
class QuarkPinnedMessageList extends StatelessWidget {
  /// Creates the list of [pins].
  const QuarkPinnedMessageList({
    required this.pins,
    required this.onOpen,
    this.canPin = false,
    this.onUnpin,
    this.maxPins = defaultMaxPins,
    this.isLoading = false,
    this.error,
    this.householdEmoji = const {},
    super.key,
  });

  /// The default per-channel pin limit.
  static const int defaultMaxPins = 25;

  /// The pinned messages, most recently pinned first.
  final List<ChatPinnedItem> pins;

  /// Called when a row is tapped to jump to the original message.
  final ValueChanged<ChatPinnedItem> onOpen;

  /// Whether the signed-in member may pin and unpin messages in this channel.
  final bool canPin;

  /// Called with a row's message id when its unpin button is tapped; shown
  /// only when [canPin] is true.
  final ValueChanged<String>? onUnpin;

  /// Maximum pinned messages allowed in the channel.
  final int maxPins;

  /// Whether the pin list is currently loading.
  final bool isLoading;

  /// User-facing sentence explaining why loading failed, composed by caller.
  final String? error;

  /// The household's custom emoji by name (#5366), drawn inline in previews.
  final Map<String, ImageProvider> householdEmoji;

  /// Empty state headline.
  static const String emptyTitle = 'No pinned messages yet';

  /// Empty state hint explaining what to pin.
  static const String emptyHint =
      'Pin Wi-Fi details, codes, or standing household notes to keep them one '
      'tap away.';

  /// Honest placeholder shown when the member does not yet hold the channel
  /// key version for a pinned message.
  static const String waitingText = 'Waiting for the channel key';

  /// Notice banner shown when the channel holds [defaultMaxPins] pins.
  static const String capacityNotice =
      'This channel has 25 pinned messages (the maximum). Unpin one to add '
      'another.';

  /// Formats the capacity notice for [maxPins].
  static String capacityText(int maxPins) =>
      'This channel has $maxPins pinned messages (the maximum). Unpin one to '
      'add another.';

  /// Tooltip on a row's unpin button.
  static const String unpinTooltip = 'Unpin message';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onUnpin = canPin ? this.onUnpin : null;
    final atCapacity = pins.length >= maxPins && maxPins > 0;

    return ListView(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      children: [
        if (error != null)
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              error,
              key: const ValueKey('pinned_list_error'),
              style: TextStyle(color: tokens.error),
            ),
          )
        else if (pins.isEmpty && isLoading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: QuarkLoader(key: ValueKey('pinned_list_loading')),
            ),
          )
        else if (pins.isEmpty)
          const EmptyStateWidget(
            key: ValueKey('pinned_list_empty'),
            icon: QuarkIcons.pinned_message,
            headline: emptyTitle,
            subtext: emptyHint,
          )
        else ...[
          if (atCapacity)
            QuarkInfoNote(
              key: const ValueKey('pinned_list_capacity_notice'),
              text: capacityText(maxPins),
            )
          else
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingMd,
                vertical: tokens.spacingXs,
              ),
              child: Text(
                '${pins.length} of $maxPins pinned',
                key: const ValueKey('pinned_list_count'),
                style: TextStyle(
                  color: tokens.mutedForeground,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          for (final item in pins)
            PinnedMessageRow(
              key: ValueKey('pinned_row_${item.messageId}'),
              item: item,
              householdEmoji: householdEmoji,
              onTap: () => onOpen(item),
              onUnpin: onUnpin == null ? null : () => onUnpin(item.messageId),
            ),
        ],
      ],
    );
  }
}
