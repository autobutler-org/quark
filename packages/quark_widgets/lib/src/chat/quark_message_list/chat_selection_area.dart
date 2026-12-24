import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// A [SelectionArea] for a message list, in which a double-click or a
/// triple-click selects only what is under the pointer.
///
/// Flutter gives a click on blank space to the nearest text, which in a list
/// of messages is often in another message. Here such a click selects
/// nothing. A single click still clears the selection, and a drag may still
/// start on blank space.
///
/// The selection toolbar is left empty: a right-click belongs to the
/// message's menu, and the copy shortcut works without one.
///
/// A part of `QuarkMessageList`, tested through it.
///
/// ```dart
/// ChatSelectionArea(child: list);
/// ```
class ChatSelectionArea extends StatefulWidget {
  /// Makes the text in [child] selectable.
  const ChatSelectionArea({required this.child, super.key});

  /// The messages.
  final Widget child;

  @override
  State<ChatSelectionArea> createState() => _ChatSelectionAreaState();
}

/// Owns the delegate, which hit-tests this widget's own render box.
class _ChatSelectionAreaState extends State<ChatSelectionArea> {
  late final _delegate = _TextOnlySelectionDelegate(_isOverText);

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  /// Whether a line of selectable text is drawn at [globalPosition].
  bool _isOverText(Offset globalPosition) {
    final box = context.findRenderObject()! as RenderBox;
    final hits = BoxHitTestResult();
    box.hitTest(hits, position: box.globalToLocal(globalPosition));
    return hits.path.map((entry) => entry.target).any((target) {
      // An icon is a paragraph too, one with no registrar.
      if (target is! RenderParagraph || target.registrar == null) return false;
      // The boxes of its lines: a paragraph is as wide as its longest line.
      final all = TextSelection(
        baseOffset: 0,
        extentOffset: target.text
            .toPlainText(includeSemanticsLabels: false)
            .length,
      );
      final position = target.globalToLocal(globalPosition);
      return target
          .getBoxesForSelection(all)
          .any((line) => line.toRect().contains(position));
    });
  }

  @override
  Widget build(BuildContext context) => SelectionArea(
    // Not null, which a touch long press on a desktop platform dereferences.
    contextMenuBuilder: (_, _) => const SizedBox.shrink(),
    child: SelectionContainer(delegate: _delegate, child: widget.child),
  );
}

/// Ignores a word or paragraph selection aimed where [isOverText] is false,
/// leaving the collapsed selection the first click made.
class _TextOnlySelectionDelegate extends StaticSelectionContainerDelegate {
  _TextOnlySelectionDelegate(this.isOverText);

  final bool Function(Offset globalPosition) isOverText;

  @override
  SelectionResult handleSelectWord(SelectWordSelectionEvent event) =>
      isOverText(event.globalPosition)
      ? super.handleSelectWord(event)
      : SelectionResult.end;

  @override
  SelectionResult handleSelectParagraph(SelectParagraphSelectionEvent event) =>
      isOverText(event.globalPosition)
      ? super.handleSelectParagraph(event)
      : SelectionResult.end;
}
