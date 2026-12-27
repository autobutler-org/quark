import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The Emoji and Stickers tabs at the top of a [ChatEmojiPicker] that can
/// send stickers (#4410): two side-by-side buttons, each the full half width
/// and at least 48dp tall, the chosen one underlined in the primary color.
/// Switching is immediate; nothing slides.
///
/// A part of `ChatEmojiPicker`, tested through it.
///
/// Key prefixes: `emoji_tab` and `sticker_tab`.
class ChatPickerTabs extends StatelessWidget {
  /// Creates the tabs with [showStickers] chosen or not.
  const ChatPickerTabs({
    required this.showStickers,
    required this.onChanged,
    super.key,
  });

  /// Whether the Stickers tab is the chosen one.
  final bool showStickers;

  /// Called with true when Stickers is tapped and false for Emoji. Tapping
  /// the chosen tab calls nothing.
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    Widget tab(String label, {required bool stickers}) {
      final selected = stickers == showStickers;
      return Expanded(
        child: Semantics(
          selected: selected,
          button: true,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: ValueKey(stickers ? 'sticker_tab' : 'emoji_tab'),
            // The chosen tab stays a working button for a screen reader; a
            // tap on it changes nothing.
            onTap: () {
              if (!selected) onChanged(stickers);
            },
            child: Container(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: selected ? tokens.primary : tokens.border,
                    width: selected ? 3 : 1,
                  ),
                ),
              ),
              child: Text(
                label,
                style: TextStyle(
                  color: selected ? tokens.foreground : tokens.mutedForeground,
                  fontWeight: selected ? FontWeight.w600 : null,
                  fontSize: 16,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        tab('Emoji', stickers: false),
        tab('Stickers', stickers: true),
      ],
    );
  }
}
