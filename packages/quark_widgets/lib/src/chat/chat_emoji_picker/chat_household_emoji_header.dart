import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The heading over the household's own emoji (#5366) in a `ChatEmojiPicker`,
/// with its buttons: "Add emoji" with [onAdd], and with [onRemovingChanged]
/// "Remove", which reads "Done" while [isRemoving]. They wrap under the
/// heading when they do not fit beside it.
///
/// A part of `ChatEmojiPicker`, tested through it.
///
/// Key prefixes: `household_emoji_add` and `household_emoji_remove`.
class ChatHouseholdEmojiHeader extends StatelessWidget {
  /// Creates the heading.
  const ChatHouseholdEmojiHeader({
    this.onAdd,
    this.isRemoving = false,
    this.onRemovingChanged,
    super.key,
  });

  /// Called when "Add emoji" is tapped. Null leaves it out.
  final VoidCallback? onAdd;

  /// Whether a tap on an emoji removes it.
  final bool isRemoving;

  /// Called with the new [isRemoving] when "Remove" or "Done" is tapped. Null
  /// leaves the button out.
  final ValueChanged<bool>? onRemovingChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onAdd = this.onAdd;
    final onRemovingChanged = this.onRemovingChanged;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            isRemoving ? 'Tap one to remove it' : 'Custom',
            style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
          ),
          Wrap(
            children: [
              if (onAdd != null)
                TextButton.icon(
                  key: const ValueKey('household_emoji_add'),
                  onPressed: onAdd,
                  icon: const Icon(QuarkIcons.add, size: 18),
                  label: const Text('Add emoji'),
                ),
              if (onRemovingChanged != null)
                TextButton(
                  key: const ValueKey('household_emoji_remove'),
                  onPressed: () => onRemovingChanged(!isRemoving),
                  child: Text(isRemoving ? 'Done' : 'Remove'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
