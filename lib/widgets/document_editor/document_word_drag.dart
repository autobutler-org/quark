import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:material_ui/material_ui.dart';

/// Makes a drag that begins with a double-click select whole words in the
/// Quill editor below it, the way Flutter's own text fields do (#5716).
///
/// flutter_quill 11.6 selects the word on the double-click, then starts the
/// selection over at the pointer and moves it by letter. It has no setting for
/// its drags, so while the button is held after a double-click this works out
/// the words from the pointer and puts them back whenever Quill selects
/// letters. Only for a mouse or trackpad: a finger's drag scrolls.
///
/// Drop it once flutter_quill selects words in such a drag itself.
class DocumentWordDrag extends StatefulWidget {
  /// The controller of the editor in [child].
  final QuillController controller;

  /// The editor in [child], for where its words are.
  final GlobalKey<EditorState> editorKey;

  /// The editor.
  final Widget child;

  const DocumentWordDrag({
    required this.controller,
    required this.editorKey,
    required this.child,
    super.key,
  });

  @override
  State<DocumentWordDrag> createState() => _DocumentWordDragState();
}

class _DocumentWordDragState extends State<DocumentWordDrag> {
  /// Where the last click was, if it was not part of a double-click or a drag.
  /// [_clickTimer] forgets it once a second one would be too late.
  Offset? _lastClick;
  Timer? _clickTimer;

  /// Where the button now held went down, until the pointer leaves the spot.
  Offset? _down;

  /// The double-clicked word, while the button is held after it.
  TextRange? _word;

  /// Where the pointer is in that drag.
  Offset _pointer = Offset.zero;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_keepWords);
  }

  @override
  void didUpdateWidget(DocumentWordDrag oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_keepWords);
    widget.controller.addListener(_keepWords);
    _word = null;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_keepWords);
    _clickTimer?.cancel();
    super.dispose();
  }

  void _onDown(PointerDownEvent event) {
    final last = _lastClick;
    _clickTimer?.cancel();
    _lastClick = null;
    _down = null;
    _word = null;
    if (event.kind != PointerDeviceKind.mouse ||
        event.buttons != kPrimaryMouseButton ||
        HardwareKeyboard.instance.isShiftPressed) {
      return;
    }
    if (last != null && (event.position - last).distance <= kDoubleTapSlop) {
      _pointer = event.position;
      _word = _wordAt(event.position);
    } else {
      _down = event.position;
    }
  }

  void _onMove(PointerMoveEvent event) {
    if (_word != null) {
      _pointer = event.position;
      _keepWords();
    } else if (_down case final down?
        when (event.position - down).distance > kPrecisePointerPanSlop) {
      _down = null;
    }
  }

  void _onUp(PointerUpEvent event) {
    if (_down != null) {
      _lastClick = event.position;
      _clickTimer = Timer(kDoubleTapTimeout, () => _lastClick = null);
      _down = null;
    }
    // Quill handles the last move of its drag after this, still by letter.
    scheduleMicrotask(() => _word = null);
  }

  /// Selects from the double-clicked word to the one at the pointer. Runs
  /// again from its own change, which finds nothing left to do.
  void _keepWords() {
    final word = _word;
    if (word == null) return;
    final other = _wordAt(_pointer);
    if (other == null) return;
    final words = TextSelection(
      baseOffset: word.start < other.start ? word.start : other.start,
      extentOffset: word.end > other.end ? word.end : other.end,
    );
    final now = widget.controller.selection;
    if (now.start == words.start && now.end == words.end) return;
    widget.controller.updateSelection(words, ChangeSource.local);
  }

  /// The word drawn at [global].
  TextRange? _wordAt(Offset global) {
    final editor = widget.editorKey.currentState?.renderEditor;
    if (editor == null || !editor.hasSize) return null;
    var position = editor.getPositionForOffset(global);
    // On the right half of a letter the position is the one after it, which
    // for a word's last letter belongs to the space that follows.
    final caret = editor.getLocalRectForCaret(position);
    final local = editor.globalToLocal(global);
    if (position.offset > 0 &&
        local.dx < caret.left &&
        local.dy >= caret.top &&
        local.dy <= caret.bottom) {
      position = TextPosition(offset: position.offset - 1);
    }
    return editor.selectWordAtPosition(position);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _onDown,
    onPointerMove: _onMove,
    onPointerUp: _onUp,
    onPointerCancel: (_) {
      _down = null;
      _word = null;
    },
    child: widget.child,
  );
}
