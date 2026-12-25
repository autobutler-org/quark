import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_emoji_controller.dart';
import 'package:quark/controllers/chat_pins_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The open channel's pinned chat messages (#5498) as a
/// `QuarkPinnedMessageList`, fed from [pins] and kept current as it changes.
/// Choosing a row fires [onOpen] to jump to the original message in the
/// timeline; when [canPin] is true, each row's unpin button fires [onUnpin]
/// with its message id.
///
/// Keys are `QuarkPinnedMessageList`'s.
class ChatPinnedListSheet extends StatelessWidget {
  /// Creates the sheet body for [pins].
  const ChatPinnedListSheet({
    required this.pins,
    required this.authorName,
    required this.pinnerName,
    required this.shownLine,
    required this.onOpen,
    required this.emoji,
    this.canPin = false,
    this.onUnpin,
    super.key,
  });

  /// The active channel's pins controller.
  final ChatPinsController pins;

  /// Resolves a message author's display name in the open channel.
  final String Function(int userId) authorName;

  /// Resolves a pinner's display name in the open channel, given a server
  /// fallback name.
  final String Function(int userId, String fallbackName) pinnerName;

  /// Replaces `@username` mentions in a decrypted preview with nicknames.
  final String Function(String line) shownLine;

  /// Jumps to the tapped pinned message in the channel timeline.
  final ValueChanged<ChatPinnedItem> onOpen;

  /// Whether the signed-in member may unpin messages in the channel.
  final bool canPin;

  /// Unpins a message by id when [canPin] is true.
  final ValueChanged<String>? onUnpin;

  /// The household's custom emoji (#5366), drawn inline in previews.
  final ChatEmojiController emoji;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([pins, emoji]),
    builder: (context, _) {
      final error = pins.error;
      return QuarkPinnedMessageList(
        pins: pins.items(
          authorName: authorName,
          pinnerName: pinnerName,
          shownLine: shownLine,
        ),
        maxPins: pins.maxPins,
        canPin: canPin,
        isLoading: pins.isLoading,
        error: error == null
            ? null
            : Errors.message(error, 'load pinned messages'),
        onOpen: onOpen,
        onUnpin: canPin ? onUnpin : null,
        householdEmoji: emoji.emoji,
      );
    },
  );
}
