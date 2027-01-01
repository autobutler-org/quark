import 'package:material_ui/material_ui.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One of the alert levels in a channel's settings menu (#5629), with a tick
/// before the one in force. The others keep the tick's room, so the labels
/// line up, and a screen reader hears which is chosen.
///
/// Key: `chat_channel_alerts_<level>`, such as `chat_channel_alerts_mentions`,
/// on the item.
class ChatAlertLevelMenuItem extends StatelessWidget {
  /// Creates the item for [level].
  const ChatAlertLevelMenuItem({
    required this.level,
    required this.isSelected,
    required this.onPressed,
    super.key,
  });

  /// The level a tap chooses.
  final ChatAlertLevel level;

  /// Whether the channel is at [level] now.
  final bool isSelected;

  /// Chooses [level].
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final note = level.note;
    return MergeSemantics(
      child: Semantics(
        checked: isSelected,
        inMutuallyExclusiveGroup: true,
        child: MenuItemButton(
          key: ValueKey('chat_channel_alerts_${level.name}'),
          onPressed: onPressed,
          child: quarkMenuLabel(
            leading: isSelected
                ? Icon(QuarkIcons.check, color: tokens.primary)
                : const SizedBox.shrink(),
            label: note == null
                ? Text(level.label)
                : Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 220),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(level.label),
                          Text(
                            note,
                            style: TextStyle(
                              color: tokens.mutedForeground,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
