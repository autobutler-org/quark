import 'package:material_ui/material_ui.dart';

import '../../core/quark_tint_badge.dart';
import '../../models/chat_household_admin_models.dart';
import '../../theme/quark_tokens.dart';

/// One channel metadata event row in `QuarkChatAdminPanel` (#3555, #5553):
/// channel name, summary sentence, timestamp, and an explicit **Unverified**
/// badge whenever the event carries no Ed25519 signature.
class ChatAdminActivityRow extends StatelessWidget {
  /// Creates a row for [event].
  const ChatAdminActivityRow({required this.event, super.key});

  /// The metadata event item.
  final ChatAdminActivityItem event;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);

    return Padding(
      key: ValueKey('chat_admin_event_row_${event.id}'),
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingXs,
        children: [
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '#${event.channelName}',
                style: TextStyle(
                  color: tokens.foreground,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                event.timestampLabel,
                style: TextStyle(
                  color: tokens.mutedForeground,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (!event.verified)
                QuarkTintBadge(
                  key: ValueKey('chat_admin_unverified_${event.id}'),
                  label: 'Unverified',
                  color: tokens.warning,
                  dense: true,
                ),
            ],
          ),
          Text(
            event.summary,
            style: TextStyle(color: tokens.secondaryForeground, fontSize: 13),
          ),
        ],
      ),
    );
  }
}
