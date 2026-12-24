import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../../chat_household_emoji_image.dart';

/// A household emoji (#5366) in a line of a message: its picture, which is
/// read out by its name and copied as [text].
///
/// A widget inside text is left out of a copied selection, so [text] is under
/// the picture as well, invisible, stretched to its size and selected all or
/// nothing; the selection's color shows around the picture.
///
/// A part of `ChatMessageBody`, tested through it and `QuarkMessageList`. It
/// has no keys, like the spans around it.
class ChatInlineEmoji extends StatefulWidget {
  /// Creates the emoji [name], typed as [text].
  const ChatInlineEmoji({
    required this.name,
    required this.text,
    required this.image,
    required this.size,
    super.key,
  });

  /// The emoji's name, without colons.
  final String name;

  /// What was typed for it, `:name:`.
  final String text;

  /// Its picture.
  final ImageProvider image;

  /// The width and height, in logical pixels.
  final double size;

  /// How big an emoji is beside text, as a multiple of the font size.
  static const double scale = 1.25;

  @override
  State<ChatInlineEmoji> createState() => _ChatInlineEmojiState();
}

/// Owns the selection delegate, which Flutter disposes of by hand.
class _ChatInlineEmojiState extends State<ChatInlineEmoji> {
  final _selection = _WholeSelectionDelegate();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final picture = ChatHouseholdEmojiImage(
      name: widget.name,
      image: widget.image,
      size: widget.size,
    );
    // No image flag: the label joins the message's, and the flag would call
    // the whole message an image.
    return Semantics(
      label: widget.name,
      child: ExcludeSemantics(
        child: SelectionContainer.maybeOf(context) == null
            ? picture
            : Stack(
                children: [
                  Positioned.fill(
                    child: SelectionContainer(
                      delegate: _selection,
                      child: FittedBox(
                        fit: BoxFit.fill,
                        child: Text(
                          widget.text,
                          maxLines: 1,
                          style: const TextStyle(color: Colors.transparent),
                        ),
                      ),
                    ),
                  ),
                  picture,
                ],
              ),
      ),
    );
  }
}

/// Selects everything in it once a selection reaches it, so no copy ends
/// halfway through a name.
class _WholeSelectionDelegate extends StaticSelectionContainerDelegate {
  Offset? _start;
  Offset? _end;

  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    final box = Offset.zero & containerSize;
    final position = MatrixUtils.transformPoint(
      getTransformTo(null)..invert(),
      event.globalPosition,
    );
    final edge = SelectionUtils.adjustDragOffset(box, position);
    if (event.type == SelectionEventType.startEdgeUpdate) {
      _start = edge;
    } else {
      _end = edge;
    }
    final (start, end) = (_start, _end);
    if (start != null &&
        end != null &&
        !Rect.fromPoints(start, end).intersect(box).isEmpty) {
      handleSelectAll(const SelectAllSelectionEvent());
    } else {
      super.handleClearSelection(const ClearSelectionEvent());
    }
    return SelectionUtils.getResultBasedOnRect(box, position);
  }

  @override
  SelectionResult handleSelectWord(SelectWordSelectionEvent event) =>
      handleSelectAll(const SelectAllSelectionEvent());

  @override
  SelectionResult handleClearSelection(ClearSelectionEvent event) {
    _start = _end = null;
    return super.handleClearSelection(event);
  }
}
