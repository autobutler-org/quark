import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_tint_badge.dart';
import '../../models/chat_household_admin_models.dart';
import '../../theme/quark_tokens.dart';

/// One named channel row in `QuarkChatAdminPanel` (#3555, #5553): channel name,
/// member count and formatted storage, key-grant or ownership badge, and a
/// **Transfer ownership** button.
class ChatAdminChannelRow extends StatelessWidget {
  /// Creates a row for [channel].
  const ChatAdminChannelRow({
    required this.channel,
    this.isBusy = false,
    this.onTransferOwnership,
    super.key,
  });

  /// The channel's metadata, storage, and key-grant health.
  final ChatAdminChannelHealthItem channel;

  /// Disables actions while a change is saving.
  final bool isBusy;

  /// Called when **Transfer ownership** is tapped for this channel.
  final ValueChanged<ChatAdminChannelHealthItem>? onTransferOwnership;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onTransfer = onTransferOwnership;
    final memberLabel = channel.memberCount == 1
        ? '1 member'
        : '${channel.memberCount} members';

    return Padding(
      key: ValueKey('chat_admin_channel_row_${channel.id}'),
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingSm,
        children: [
          Row(
            children: [
              Icon(QuarkIcons.tag, size: 16, color: tokens.secondaryForeground),
              SizedBox(width: tokens.spacingXs),
              Expanded(
                child: Text(
                  channel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tokens.foreground,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (channel.isAnonymous) ...[
                SizedBox(width: tokens.spacingXs),
                Tooltip(
                  message: 'Anonymous channel',
                  child: Icon(
                    QuarkIcons.visibility_off,
                    size: 16,
                    color: tokens.mutedForeground,
                  ),
                ),
              ],
              if (channel.isPrivate) ...[
                SizedBox(width: tokens.spacingXs),
                Tooltip(
                  message: 'Private channel',
                  child: Icon(
                    QuarkIcons.lock_outline,
                    size: 16,
                    color: tokens.mutedForeground,
                  ),
                ),
              ],
            ],
          ),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '$memberLabel · ${channel.formattedStorage}',
                style: TextStyle(
                  color: tokens.secondaryForeground,
                  fontSize: 13,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (channel.needsOwner)
                QuarkTintBadge(
                  key: ValueKey('chat_admin_no_owner_${channel.id}'),
                  label: 'No owner',
                  color: tokens.error,
                  dense: true,
                ),
              if (channel.waitingForKeyHolder)
                QuarkTintBadge(
                  key: ValueKey('chat_admin_waiting_keys_${channel.id}'),
                  label:
                      'Waiting for key grant (${channel.membersMissingLatestKey})',
                  color: tokens.warning,
                  dense: true,
                ),
              if (!channel.needsOwner && !channel.waitingForKeyHolder)
                QuarkTintBadge(
                  key: ValueKey('chat_admin_keys_healthy_${channel.id}'),
                  label: 'Keys healthy',
                  color: tokens.success,
                  dense: true,
                ),
            ],
          ),
          if (onTransfer != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: ValueKey('chat_admin_transfer_${channel.id}'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
                onPressed: isBusy ? null : () => onTransfer(channel),
                icon: const Icon(QuarkIcons.person_outline, size: 18),
                label: const Text('Transfer ownership'),
              ),
            ),
        ],
      ),
    );
  }
}
