import 'package:material_ui/material_ui.dart';

import '../../models/chat_household_admin_models.dart';
import '../../theme/quark_tokens.dart';

/// Displays household chat totals across named channels (#3555, #5553):
/// channel count, live message count, total encrypted storage, and how many
/// channels need attention.
class ChatAdminSummaryStrip extends StatelessWidget {
  /// Creates the summary strip for [summary].
  const ChatAdminSummaryStrip({required this.summary, super.key});

  /// Household totals across named channels.
  final ChatAdminSummaryData summary;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final channelWord = summary.channelCount == 1 ? 'channel' : 'channels';
    final messageWord = summary.totalMessages == 1 ? 'message' : 'messages';
    final attentionLabel = summary.channelsNeedingAttention == 0
        ? 'All channels healthy'
        : '${summary.channelsNeedingAttention} needing attention';
    final attentionColor = summary.channelsNeedingAttention == 0
        ? tokens.secondaryForeground
        : tokens.warning;

    return DecoratedBox(
      key: const ValueKey('chat_admin_summary'),
      decoration: BoxDecoration(
        color: tokens.background,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Wrap(
          spacing: tokens.spacingMd,
          runSpacing: tokens.spacingXs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${summary.channelCount} $channelWord',
              style: TextStyle(
                color: tokens.foreground,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Text(
              '${summary.totalMessages} $messageWord',
              style: TextStyle(
                color: tokens.secondaryForeground,
                fontSize: 13,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Text(
              summary.formattedStorage,
              style: TextStyle(
                color: tokens.secondaryForeground,
                fontSize: 13,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Text(
              attentionLabel,
              key: const ValueKey('chat_admin_attention_count'),
              style: TextStyle(
                color: attentionColor,
                fontSize: 13,
                fontWeight: summary.channelsNeedingAttention == 0
                    ? FontWeight.w500
                    : FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
