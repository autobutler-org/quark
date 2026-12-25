import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/chat_sticker_item.dart';
import '../theme/quark_tokens.dart';
import 'chat_emoji.dart';
import 'chat_emoji_picker/chat_emoji_grid.dart';
import 'chat_emoji_picker/chat_household_emoji_header.dart';
import 'chat_emoji_picker/chat_picker_tabs.dart';
import 'chat_emoji_picker/chat_sticker_grid.dart';
import 'chat_stickers.dart';

/// Opens the full emoji picker, or [pickMore] when the caller has its own,
/// and fires [onPick] with what was chosen. Dismissing fires nothing.
void requestMoreEmoji(
  BuildContext context, {
  required String messageId,
  required ValueChanged<String> onPick,
  Future<String?> Function(BuildContext context, String messageId)? pickMore,
}) {
  unawaited(
    _request(context, messageId: messageId, onPick: onPick, pickMore: pickMore),
  );
}

Future<void> _request(
  BuildContext context, {
  required String messageId,
  required ValueChanged<String> onPick,
  required Future<String?> Function(BuildContext context, String messageId)?
  pickMore,
}) async {
  final emoji = pickMore == null
      ? await showChatEmojiPicker(context, messageId: messageId)
      : await pickMore(context, messageId);
  if (!context.mounted || emoji == null) return;
  onPick(emoji);
}

/// Shows [ChatEmojiPicker] and resolves to the emoji chosen, or null when
/// the dialog is dismissed. [householdEmoji] is as in [ChatEmojiPicker].
Future<String?> showChatEmojiPicker(
  BuildContext context, {
  required String messageId,
  String title = 'Add reaction',
  Map<String, ImageProvider> householdEmoji = const {},
}) {
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => ChatEmojiPicker(
      messageId: messageId,
      title: title,
      householdEmoji: householdEmoji,
      onPick: (emoji) => Navigator.of(dialogContext).pop(emoji),
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );
}

/// A searchable catalog of emoji, for reacting with one the quick menu does
/// not list or inserting emoji into the composer (#4409).
///
/// The quick six stay on [ChatReactionPicker]. For reactions, this dialog is
/// what "More emoji" opens on every platform unless a caller replaces it with
/// [requestMoreEmoji]'s `pickMore`. Search matches the Unicode name and common
/// `:shortcode` aliases. The search field takes focus when the dialog opens
/// on macOS, Windows and Linux; on a touch screen it waits for a tap, so the
/// keyboard does not cover the grid. Nothing here animates.
///
/// With [onPickSticker] set, as the composer sets it, the picker has two
/// tabs, Emoji and Stickers (#4410), and opens on Emoji. The Stickers tab
/// lists [ChatStickers.catalog] under its groups, with its own search field
/// that matches each sticker's name and tags, and a tap on a sticker fires
/// [onPickSticker]. Each tab keeps its own search text while the dialog is
/// open. Without [onPickSticker] there are no tabs, as for a reaction.
///
/// The household's own emoji (#5366), [householdEmoji], are the first group of
/// the Emoji tab, matched by its search, and picking one fires [onPick] with
/// `:name:`. With [onAddEmoji] set their heading has "Add emoji", and with
/// [onRemoveEmoji] a "Remove" that turns taps on them into [onRemoveEmoji]
/// until "Done". Asking for the picture and for confirmation is the caller's.
/// The composer sets both, and Quark's own reaction picker the first;
/// [showChatEmojiPicker] only offers the emoji.
///
/// It does not close itself: [onPick], [onPickSticker] and [onClose] fire,
/// and the caller that pushed the dialog pops it (or leaves it open so
/// multiple emoji can be inserted in a row). [showChatEmojiPicker] closes
/// after one pick and returns the emoji, or null when the dialog is
/// dismissed without one.
///
/// Key prefixes: `message_emoji_search_<messageId>` on the emoji search
/// field, `message_emoji_close_<messageId>` on the close button,
/// `message_react_<messageId>_<emoji>` on each emoji, `emoji_tab` and
/// `sticker_tab` on the tabs, `sticker_search` on the sticker search field,
/// `sticker_<id>` on each sticker, `household_emoji_add` and
/// `household_emoji_remove` on the household heading's buttons, and
/// `household_emoji_remove_<name>` on each household emoji while removing.
///
/// ```dart
/// final emoji = await showChatEmojiPicker(context, messageId: id);
/// if (emoji != null) onReact(emoji);
/// ```
class ChatEmojiPicker extends StatefulWidget {
  /// Creates the picker for [messageId] (use `'composer'` in the composer).
  const ChatEmojiPicker({
    required this.messageId,
    required this.onPick,
    required this.onClose,
    this.title = 'Add reaction',
    this.onPickSticker,
    this.householdEmoji = const {},
    this.onAddEmoji,
    this.onRemoveEmoji,
    super.key,
  });

  /// The context id carried in widget keys (a message id or `'composer'`).
  final String messageId;

  /// The dialog header shown above the search field.
  final String title;

  /// Called with the emoji that was tapped.
  final ValueChanged<String> onPick;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// Called with the sticker that was tapped. Null leaves out the tabs and
  /// the stickers.
  final ValueChanged<ChatStickerItem>? onPickSticker;

  /// The household's own emoji by name, each with a picture already on this
  /// device. One named like a built-in shortcode can't be picked, only
  /// removed.
  final Map<String, ImageProvider> householdEmoji;

  /// Called when "Add emoji" is tapped. Null leaves the button out.
  final VoidCallback? onAddEmoji;

  /// Called with the name of a household emoji to remove. Null leaves
  /// "Remove" out.
  final ValueChanged<String>? onRemoveEmoji;

  @override
  State<ChatEmojiPicker> createState() => _ChatEmojiPickerState();
}

/// The search text and the open tab are the dialog's own, thrown away when
/// it closes.
class _ChatEmojiPickerState extends State<ChatEmojiPicker> {
  final _search = TextEditingController();
  final _stickerSearch = TextEditingController();
  bool _showStickers = false;

  /// Whether a tap on a household emoji removes it.
  bool _removing = false;

  @override
  void dispose() {
    _search.dispose();
    _stickerSearch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final height = MediaQuery.sizeOf(context).height;
    final messageId = widget.messageId;
    final onPickSticker = widget.onPickSticker;
    final stickers = onPickSticker != null && _showStickers;
    final query = _search.text;
    final onRemoveEmoji = widget.onRemoveEmoji;
    final household = widget.householdEmoji;
    final canRemove = onRemoveEmoji != null && household.isNotEmpty;
    final removing = _removing && canRemove;
    // One named like a built-in shortcode can't be picked, only removed.
    final names = removing
        ? household.keys.where((name) => name.contains(query.trim()))
        : ChatEmojis.searchHousehold(query, household.keys);
    final shown = {for (final name in names) name: household[name]!};
    // On a touch screen the keyboard would rise over the grid before anyone
    // asked to search (#4073).
    final autofocus = switch (Theme.of(context).platform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };

    return Dialog(
      insetPadding: EdgeInsets.all(tokens.spacingMd),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 420,
          maxHeight: height - tokens.spacingMd * 2,
        ),
        child: SizedBox(
          height: math.min(520, height - tokens.spacingLg * 2),
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingSm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        style: TextStyle(
                          color: tokens.foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      key: ValueKey('message_emoji_close_$messageId'),
                      tooltip: 'Close',
                      onPressed: widget.onClose,
                      icon: Icon(
                        QuarkIcons.close,
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ],
                ),
                if (onPickSticker != null) ...[
                  ChatPickerTabs(
                    showStickers: _showStickers,
                    onChanged: (value) => setState(() => _showStickers = value),
                  ),
                  SizedBox(height: tokens.spacingSm),
                ],
                TextField(
                  key: ValueKey(
                    stickers
                        ? 'sticker_search'
                        : 'message_emoji_search_$messageId',
                  ),
                  controller: stickers ? _stickerSearch : _search,
                  autofocus: autofocus,
                  decoration: InputDecoration(
                    hintText: stickers ? 'Search stickers' : 'Search emoji',
                    prefixIcon: const Icon(QuarkIcons.search),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                SizedBox(height: tokens.spacingSm),
                Expanded(
                  child: onPickSticker != null && _showStickers
                      ? ChatStickerGrid(
                          stickers: ChatStickers.search(_stickerSearch.text),
                          onPick: onPickSticker,
                        )
                      : ChatEmojiGrid(
                          messageId: messageId,
                          emoji: removing
                              ? const []
                              : ChatEmojis.searchCatalog(query),
                          onPick: widget.onPick,
                          household: shown,
                          householdHeader:
                              shown.isEmpty &&
                                  !removing &&
                                  (query.trim().isNotEmpty ||
                                      widget.onAddEmoji == null && !canRemove)
                              ? null
                              : ChatHouseholdEmojiHeader(
                                  onAdd: removing ? null : widget.onAddEmoji,
                                  isRemoving: removing,
                                  onRemovingChanged: canRemove
                                      ? (value) =>
                                            setState(() => _removing = value)
                                      : null,
                                ),
                          onRemoveHousehold: removing ? onRemoveEmoji : null,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
