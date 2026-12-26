import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/chat_household_admin_models.dart';
import '../../theme/quark_tokens.dart';

/// One active household member row in `QuarkChatAdminPanel` (#3555, #5553):
/// username, direct non-default channel count, and a **Remove from all
/// channels** action.
class ChatAdminMemberRow extends StatelessWidget {
  /// Creates a row for [member].
  const ChatAdminMemberRow({
    required this.member,
    this.isBusy = false,
    this.onRemoveFromChannels,
    super.key,
  });

  /// The household account summary.
  final ChatAdminMemberItem member;

  /// Disables actions while a change is saving.
  final bool isBusy;

  /// Called when **Remove from all channels** is tapped for this account.
  final ValueChanged<ChatAdminMemberItem>? onRemoveFromChannels;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onRemove = onRemoveFromChannels;
    final channelLabel = member.directChannelCount == 1
        ? '1 non-default channel'
        : '${member.directChannelCount} non-default channels';

    return Padding(
      key: ValueKey('chat_admin_member_row_${member.userId}'),
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingSm,
        children: [
          Row(
            children: [
              Icon(
                QuarkIcons.person_outline,
                size: 18,
                color: tokens.secondaryForeground,
              ),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      member.username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tokens.foreground,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      channelLabel,
                      style: TextStyle(
                        color: tokens.secondaryForeground,
                        fontSize: 13,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (onRemove != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: ValueKey('chat_admin_remove_member_${member.userId}'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: tokens.error,
                ),
                onPressed: isBusy || member.directChannelCount == 0
                    ? null
                    : () => onRemove(member),
                icon: const Icon(QuarkIcons.remove_circle_outline, size: 18),
                label: const Text('Remove from all channels'),
              ),
            ),
        ],
      ),
    );
  }
}
