import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/book_selection.dart';
import '../../models/book_selection_action.dart';
import '../quark_book_selection_menu.dart';
import '../quark_book_view.dart';
import 'book_selection_controller.dart';
import 'book_selection_handle.dart';

/// Draws the draggable selection handles and floating `QuarkBookSelectionMenu`
/// over a `QuarkBookView` surface.
///
/// Only the handles and menu consume pointer hits; every other pixel passes
/// straight through to the book underneath.
class BookSelectionOverlay extends StatefulWidget {
  /// Creates a selection overlay bound to [controller].
  const BookSelectionOverlay({
    required this.controller,
    required this.chapterBuilder,
    this.actionsBuilder,
    this.scrollController,
    this.onHandleDragUpdate,
    this.onHandleDragEnd,
    super.key,
  });

  /// Selection state and slice registry for the active book surface.
  final BookSelectionController controller;

  /// Supplies chapter blocks when extracting text during handle drags.
  final BookChapterBuilder chapterBuilder;

  /// Builds the menu actions for the active selection; null leaves no menu.
  final List<BookSelectionAction> Function(BookSelection selection)?
  actionsBuilder;

  /// Optional scroll controller in scrolling mode so handles follow scrolling.
  final ScrollController? scrollController;

  /// Called with the raw global pointer position while dragging a handle (used
  /// by paged mode to turn pages at viewport edges).
  final ValueChanged<Offset>? onHandleDragUpdate;

  /// Called when a handle drag finishes or cancels.
  final VoidCallback? onHandleDragEnd;

  @override
  State<BookSelectionOverlay> createState() => _BookSelectionOverlayState();
}

class _BookSelectionOverlayState extends State<BookSelectionOverlay> {
  final _overlayKey = GlobalKey();
  BookSelectionGeometry _geometry = BookSelectionGeometry.empty;
  bool _refreshScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onStateChanged);
    widget.scrollController?.addListener(_onStateChanged);
  }

  @override
  void didUpdateWidget(BookSelectionOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onStateChanged);
      widget.controller.addListener(_onStateChanged);
    }
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController?.removeListener(_onStateChanged);
      widget.scrollController?.addListener(_onStateChanged);
    }
    if (widget.controller.hasSelection) {
      _scheduleRefresh();
    } else if (_geometry != BookSelectionGeometry.empty) {
      _geometry = BookSelectionGeometry.empty;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onStateChanged);
    widget.scrollController?.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    if (!widget.controller.hasSelection) {
      if (_geometry != BookSelectionGeometry.empty) {
        setState(() => _geometry = BookSelectionGeometry.empty);
      } else {
        setState(() {});
      }
      return;
    }
    final box = _overlayKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached) {
      _geometry = widget.controller.computeOverlayGeometry(box);
    }
    setState(() {});
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (!mounted) return;
      _recomputeGeometry();
    });
  }

  void _recomputeGeometry() {
    final box = _overlayKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final next = widget.controller.computeOverlayGeometry(box);
    if (next != _geometry) {
      setState(() => _geometry = next);
    }
  }

  void _handleDragUpdate(Offset adjustedGlobal) {
    widget.controller.updateHandleDrag(adjustedGlobal, widget.chapterBuilder);
    widget.onHandleDragUpdate?.call(adjustedGlobal);
  }

  void _handleDragEnd() {
    widget.controller.endDrag();
    widget.onHandleDragEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final selection = widget.controller.selection;
    final actionsBuilder = widget.actionsBuilder;
    final actions =
        selection != null &&
            !widget.controller.isDragging &&
            actionsBuilder != null
        ? actionsBuilder(selection)
        : const <BookSelectionAction>[];

    final startCaret = selection == null ? null : _geometry.startCaret;
    final endCaret = selection == null ? null : _geometry.endCaret;
    final selectionRect = selection == null ? null : _geometry.selectionRect;

    return Stack(
      key: _overlayKey,
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        if (startCaret != null)
          BookSelectionHandle(
            caretRect: startCaret,
            isStart: true,
            onDragStart: () => widget.controller.startHandleDrag(isStart: true),
            onDragUpdate: _handleDragUpdate,
            onDragEnd: _handleDragEnd,
          ),
        if (endCaret != null)
          BookSelectionHandle(
            caretRect: endCaret,
            isStart: false,
            onDragStart: () =>
                widget.controller.startHandleDrag(isStart: false),
            onDragUpdate: _handleDragUpdate,
            onDragEnd: _handleDragEnd,
          ),
        if (selectionRect != null && actions.isNotEmpty)
          QuarkBookSelectionMenu(
            selectionRect: selectionRect,
            actions: actions,
          ),
      ],
    );
  }
}
