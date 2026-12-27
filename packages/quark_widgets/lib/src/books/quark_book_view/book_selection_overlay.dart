import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/book_highlight.dart';
import '../../models/book_highlight_color.dart';
import '../../models/book_selection.dart';
import '../../models/book_selection_action.dart';
import '../../theme/quark_tokens.dart';
import '../quark_book_highlight_menu.dart';
import '../quark_book_selection_menu.dart';
import '../quark_book_view.dart';
import 'book_selection_controller.dart';
import 'book_selection_handle.dart';

/// Draws the draggable selection handles, floating `QuarkBookSelectionMenu`,
/// margin note markers, and floating `QuarkBookHighlightMenu` over a
/// `QuarkBookView` surface.
///
/// Only the handles, note markers, and menus consume pointer hits; every other
/// pixel passes straight through to the book underneath.
class BookSelectionOverlay extends StatefulWidget {
  /// Creates a selection and annotation overlay bound to [controller].
  const BookSelectionOverlay({
    required this.controller,
    required this.chapterBuilder,
    this.highlights = const [],
    this.actionsBuilder,
    this.onHighlightColorChanged,
    this.onHighlightNoteTap,
    this.onHighlightCopy,
    this.onHighlightRemove,
    this.scrollController,
    this.onHandleDragUpdate,
    this.onHandleDragEnd,
    super.key,
  });

  /// Selection and active-highlight controller for the book surface.
  final BookSelectionController controller;

  /// Supplies chapter blocks when extracting text during handle drags.
  final BookChapterBuilder chapterBuilder;

  /// Saved highlights visible in the book; those carrying a note get a margin
  /// marker, and tapping any highlight opens `QuarkBookHighlightMenu`.
  final List<BookHighlight> highlights;

  /// Builds the menu actions for the active selection; null leaves no menu.
  final List<BookSelectionAction> Function(BookSelection selection)?
  actionsBuilder;

  /// Called when the reader picks a new color in the highlight edit menu.
  final void Function(BookHighlight highlight, BookHighlightColor color)?
  onHighlightColorChanged;

  /// Called when the reader taps **Note** in the highlight edit menu or taps a
  /// margin note marker directly.
  final ValueChanged<BookHighlight>? onHighlightNoteTap;

  /// Called when the reader taps **Copy** in the highlight edit menu.
  final ValueChanged<BookHighlight>? onHighlightCopy;

  /// Called when the reader taps **Remove** in the highlight edit menu.
  final ValueChanged<BookHighlight>? onHighlightRemove;

  /// Optional scroll controller in scrolling mode so handles and markers follow
  /// scrolling.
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
  static const double _markerSize = 20;

  final _overlayKey = GlobalKey();
  BookSelectionGeometry _geometry = BookSelectionGeometry.empty;
  Rect? _activeHighlightRect;
  List<BookNoteMarkerGeometry> _noteMarkers = const [];
  bool _refreshScheduled = false;

  BookHighlight? _findActiveHighlight() {
    final id = widget.controller.activeHighlightId;
    if (id == null) return null;
    for (final h in widget.highlights) {
      if (h.id == id) return h;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onStateChanged);
    widget.controller.onSlicesChanged = _scheduleRefresh;
    widget.scrollController?.addListener(_onStateChanged);
    _scheduleRefresh();
  }

  @override
  void didUpdateWidget(BookSelectionOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onStateChanged);
      if (oldWidget.controller.onSlicesChanged == _scheduleRefresh) {
        oldWidget.controller.onSlicesChanged = null;
      }
      widget.controller.addListener(_onStateChanged);
      widget.controller.onSlicesChanged = _scheduleRefresh;
    }
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController?.removeListener(_onStateChanged);
      widget.scrollController?.addListener(_onStateChanged);
    }
    if (widget.controller.hasSelection ||
        widget.controller.hasActiveHighlight ||
        !listEquals(oldWidget.highlights, widget.highlights) ||
        widget.highlights.any((h) => h.hasNote)) {
      _scheduleRefresh();
    } else if (_geometry != BookSelectionGeometry.empty ||
        _activeHighlightRect != null ||
        _noteMarkers.isNotEmpty) {
      _geometry = BookSelectionGeometry.empty;
      _activeHighlightRect = null;
      _noteMarkers = const [];
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onStateChanged);
    if (widget.controller.onSlicesChanged == _scheduleRefresh) {
      widget.controller.onSlicesChanged = null;
    }
    widget.scrollController?.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    final box = _overlayKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached) {
      _computeAll(box);
    }
    setState(() {});
    _scheduleRefresh();
  }

  void _computeAll(RenderBox box) {
    _geometry = widget.controller.hasSelection
        ? widget.controller.computeOverlayGeometry(box)
        : BookSelectionGeometry.empty;
    final active = _findActiveHighlight();
    _activeHighlightRect = active == null
        ? null
        : widget.controller.computeRangeRect(box, active.range);
    _noteMarkers = widget.controller.computeNoteMarkers(box, widget.highlights);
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
    final nextGeometry = widget.controller.hasSelection
        ? widget.controller.computeOverlayGeometry(box)
        : BookSelectionGeometry.empty;
    final active = _findActiveHighlight();
    final nextHighlightRect = active == null
        ? null
        : widget.controller.computeRangeRect(box, active.range);
    final nextMarkers = widget.controller.computeNoteMarkers(
      box,
      widget.highlights,
    );
    if (nextGeometry != _geometry ||
        nextHighlightRect != _activeHighlightRect ||
        !listEquals(nextMarkers, _noteMarkers)) {
      setState(() {
        _geometry = nextGeometry;
        _activeHighlightRect = nextHighlightRect;
        _noteMarkers = nextMarkers;
      });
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
    final tokens = QuarkTokens.of(context);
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

    final activeHighlight = selection == null ? _findActiveHighlight() : null;
    final activeRect = activeHighlight == null ? null : _activeHighlightRect;

    return Stack(
      key: _overlayKey,
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        for (final marker in _noteMarkers)
          _NoteMarginMarker(
            marker: marker,
            markerSize: _markerSize,
            tokens: tokens,
            onTap: () {
              final handler = widget.onHighlightNoteTap;
              if (handler != null) {
                widget.controller.clearActiveHighlight();
                handler(marker.highlight);
              } else {
                widget.controller.selectHighlight(marker.highlight.id);
              }
            },
          ),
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
        if (activeHighlight != null && activeRect != null)
          QuarkBookHighlightMenu(
            selectedColor: activeHighlight.color,
            hasNote: activeHighlight.hasNote,
            anchorRect: activeRect,
            onColorSelected: (color) =>
                widget.onHighlightColorChanged?.call(activeHighlight, color),
            onNote: () {
              widget.controller.clearActiveHighlight();
              widget.onHighlightNoteTap?.call(activeHighlight);
            },
            onCopy: () {
              widget.controller.clearActiveHighlight();
              widget.onHighlightCopy?.call(activeHighlight);
            },
            onRemove: () {
              widget.controller.clearActiveHighlight();
              widget.onHighlightRemove?.call(activeHighlight);
            },
          ),
      ],
    );
  }
}

class _NoteMarginMarker extends StatelessWidget {
  const _NoteMarginMarker({
    required this.marker,
    required this.markerSize,
    required this.tokens,
    required this.onTap,
  });

  final BookNoteMarkerGeometry marker;
  final double markerSize;
  final QuarkTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final left = math.max(2.0, marker.sliceBounds.left - markerSize - 2);
    final top = math.max(0.0, marker.firstLineRect.center.dy - markerSize / 2);
    return Positioned(
      left: left,
      top: top,
      child: Tooltip(
        message: 'Note',
        child: Semantics(
          button: true,
          label: 'Note on passage',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: ValueKey('book_note_marker_${marker.highlight.id}'),
              onTap: onTap,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: markerSize,
                height: markerSize,
                child: Center(
                  child: Icon(
                    QuarkIcons.reader_note_filled,
                    size: 16,
                    color: tokens.primary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
