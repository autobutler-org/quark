import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/quark_file_tree_item.dart';
import 'quark_file_tree/quark_file_tree_message_row.dart';
import 'quark_file_tree/quark_file_tree_row.dart';

/// A folder tree of files: folders expand in place, files open beside it.
///
/// The caller owns the tree. It flattens whatever is expanded into [items],
/// one [QuarkFileTreeItem] per visible row in display order, fetches a
/// folder's children when [onToggle] asks to expand it, and says which row is
/// open with [selectedId]. The tree never fetches and never builds a row that
/// is off screen: rows have one fixed height, so a folder of tens of
/// thousands of entries costs only the rows in view, and each row is keyed by
/// its id so expanding a folder above it keeps its state.
///
/// Each [QuarkFileTreeNode] can carry the storage devices it is on, drawn as
/// a dot per device in that device's color, so a Quark with USB drives shows
/// at a glance which drive holds what.
///
/// The keyboard follows the tree pattern screen readers expect. The tree is
/// one tab stop; inside it Up and Down move between rows, Home and End jump to
/// the ends, Right expands a folder or steps into it, Left collapses it or
/// steps out to its parent, Enter or Space toggles a folder or opens a file,
/// and Shift+F10 or the context-menu key calls [onContextMenu] for the row.
/// Each row tells a screen reader its name, whether it is expanded, selected,
/// or focused, and which devices it is on.
///
/// [isLoading] with no [items] draws a [QuarkLoader]; [error] with no [items]
/// draws the caller's text with a Retry that calls [onRetry]; no [items]
/// otherwise draws [emptyHeadline]. A refresh that already has rows keeps them.
///
/// Key prefixes: `file_tree_list` on the scrolling list,
/// `file_tree_row_<id>` on each file or folder row,
/// `file_tree_retry_<parentId>` on a failed folder's Retry, and
/// `file_tree_retry_root` on the Retry shown when the whole tree failed.
///
/// ```dart
/// QuarkFileTree(
///   items: const [
///     QuarkFileTreeNode(id: 'docs', depth: 0, name: 'Documents',
///         kind: QuarkFileKind.folder, isExpanded: true),
///     QuarkFileTreeNode(id: 'docs/cv.pdf', depth: 1, name: 'cv.pdf',
///         kind: QuarkFileKind.pdf),
///   ],
///   selectedId: 'docs/cv.pdf',
///   onToggle: toggleFolder,
///   onOpen: openFile,
/// )
/// ```
class QuarkFileTree extends StatefulWidget {
  /// Creates a tree over [items].
  const QuarkFileTree({
    required this.items,
    required this.onToggle,
    required this.onOpen,
    this.selectedId,
    this.isLoading = false,
    this.error,
    this.onRetry,
    this.onRetryFolder,
    this.onContextMenu,
    this.trailingBuilder,
    this.emptyHeadline = 'No files yet',
    this.emptySubtext,
    this.semanticLabel = 'File tree',
    super.key,
  });

  /// The visible rows, in display order: each folder's children follow it,
  /// one [QuarkFileTreeItem.depth] deeper.
  final List<QuarkFileTreeItem> items;

  /// The [QuarkFileTreeItem.id] of the file open beside the tree, if any. The
  /// keyboard focus follows it when it changes.
  final String? selectedId;

  /// Whether the tree's root is loading. Drawn only while [items] is empty.
  final bool isLoading;

  /// Why the tree's root failed to load, written for the user. Drawn only
  /// while [items] is empty.
  final String? error;

  /// Retries the root after [error].
  final VoidCallback? onRetry;

  /// Expands or collapses the folder with this id.
  final ValueChanged<String> onToggle;

  /// Opens the file with this id.
  final ValueChanged<String> onOpen;

  /// Retries a folder that failed to load, by its message's
  /// [QuarkFileTreeMessage.parentId].
  final ValueChanged<String>? onRetryFolder;

  /// Opens the context menu for the row with this id at a global position:
  /// on a long press, a secondary click, Shift+F10 or the context-menu key.
  final void Function(String id, Offset globalPosition)? onContextMenu;

  /// Builds the end of a file or folder row, outside its tap target (a menu
  /// button). It takes no keyboard focus; the context-menu keys reach it.
  final Widget Function(BuildContext context, QuarkFileTreeNode node)?
  trailingBuilder;

  /// The headline shown when the root has no entries.
  final String emptyHeadline;

  /// The line under [emptyHeadline].
  final String? emptySubtext;

  /// What a screen reader calls the tree.
  final String semanticLabel;

  /// The height of every row at the current text scale: at least a 48 dp
  /// touch target, taller when the text is.
  static double rowExtentOf(BuildContext context) {
    final fontSize = Theme.of(context).textTheme.bodyMedium?.fontSize ?? 14;
    final line = MediaQuery.textScalerOf(context).scale(fontSize) * 1.5;
    final extent = line + 16;
    return extent < kMinInteractiveDimension
        ? kMinInteractiveDimension
        : extent;
  }

  @override
  State<QuarkFileTree> createState() => _QuarkFileTreeState();
}

class _QuarkFileTreeState extends State<QuarkFileTree> {
  final _focusNode = FocusNode(debugLabel: 'QuarkFileTree');
  final _scrollController = ScrollController();
  final _listKey = GlobalKey();

  Map<String, int> _indexById = const {};
  String? _focusedId;
  int _lastFocusedIndex = 0;
  bool _hasFocus = false;

  @override
  void initState() {
    super.initState();
    _reindex();
    _focusedId = widget.selectedId;
  }

  @override
  void didUpdateWidget(QuarkFileTree oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.items, widget.items)) _reindex();
    if (widget.selectedId != null &&
        widget.selectedId != oldWidget.selectedId) {
      _focusedId = widget.selectedId;
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _reindex() {
    final items = widget.items;
    _indexById = {for (var i = 0; i < items.length; i++) items[i].id: i};
  }

  /// The index of the row the keyboard is on: the focused row while it is
  /// still visible, else the nearest file or folder row to where it was.
  int? get _focusedIndex {
    final items = widget.items;
    if (items.isEmpty) return null;
    final known = _indexById[_focusedId];
    if (known != null) return known;
    final start = _lastFocusedIndex.clamp(0, items.length - 1);
    for (var i = start; i >= 0; i--) {
      if (items[i] is QuarkFileTreeNode) return i;
    }
    for (var i = start + 1; i < items.length; i++) {
      if (items[i] is QuarkFileTreeNode) return i;
    }
    return null;
  }

  void _focus(int index) {
    final item = widget.items[index];
    setState(() {
      _focusedId = item.id;
      _lastFocusedIndex = index;
    });
    _reveal(index);
  }

  void _reveal(int index) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final extent = QuarkFileTree.rowExtentOf(context);
    final top = index * extent;
    final bottom = top + extent;
    if (top < position.pixels) {
      _scrollController.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _scrollController.jumpTo(
        (bottom - position.viewportDimension).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    }
  }

  int? _step(int from, int delta) {
    final items = widget.items;
    for (var i = from + delta; i >= 0 && i < items.length; i += delta) {
      if (items[i] is QuarkFileTreeNode) return i;
    }
    return null;
  }

  void _activate(QuarkFileTreeNode node) {
    if (node.isFolder) {
      widget.onToggle(node.id);
    } else {
      widget.onOpen(node.id);
    }
  }

  void _tapRow(int index, QuarkFileTreeNode node) {
    _focus(index);
    _focusNode.requestFocus();
    _activate(node);
  }

  void _openContextMenu(int index, QuarkFileTreeNode node) {
    final onContextMenu = widget.onContextMenu;
    final box = _listKey.currentContext?.findRenderObject();
    if (onContextMenu == null || box is! RenderBox || !box.hasSize) return;
    final extent = QuarkFileTree.rowExtentOf(context);
    final offset = _scrollController.hasClients ? _scrollController.offset : 0;
    final y = index * extent - offset + extent / 2;
    onContextMenu(node.id, box.localToGlobal(Offset(box.size.width / 2, y)));
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final index = _focusedIndex;
    if (index == null) return KeyEventResult.ignored;
    final node = widget.items[index] as QuarkFileTreeNode;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    var key = event.logicalKey;
    if (rtl && key == LogicalKeyboardKey.arrowLeft) {
      key = LogicalKeyboardKey.arrowRight;
    } else if (rtl && key == LogicalKeyboardKey.arrowRight) {
      key = LogicalKeyboardKey.arrowLeft;
    }

    int? target;
    if (key == LogicalKeyboardKey.arrowDown) {
      target = _step(index, 1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      target = _step(index, -1);
    } else if (key == LogicalKeyboardKey.home) {
      target = _step(-1, 1);
    } else if (key == LogicalKeyboardKey.end) {
      target = _step(widget.items.length, -1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (!node.isFolder) return KeyEventResult.handled;
      if (!node.isExpanded) {
        widget.onToggle(node.id);
        return KeyEventResult.handled;
      }
      final next = _step(index, 1);
      final child = next == null ? null : widget.items[next];
      if (child != null && child.depth > node.depth) target = next;
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (node.isFolder && node.isExpanded) {
        widget.onToggle(node.id);
        return KeyEventResult.handled;
      }
      for (var i = index - 1; i >= 0; i--) {
        final item = widget.items[i];
        if (item is QuarkFileTreeNode && item.depth < node.depth) {
          target = i;
          break;
        }
      }
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      _activate(node);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.contextMenu ||
        (key == LogicalKeyboardKey.f10 &&
            HardwareKeyboard.instance.isShiftPressed)) {
      _openContextMenu(index, node);
      return KeyEventResult.handled;
    } else {
      return KeyEventResult.ignored;
    }
    if (target != null) _focus(target);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) {
      if (widget.error != null) {
        return EmptyStateWidget(
          icon: QuarkIcons.error_outline,
          headline: widget.error!,
          action: widget.onRetry == null
              ? null
              : FilledButton(
                  key: const ValueKey('file_tree_retry_root'),
                  onPressed: widget.onRetry,
                  child: const Text('Retry'),
                ),
        );
      }
      if (widget.isLoading) return const Center(child: QuarkLoader());
      return EmptyStateWidget(
        icon: QuarkIcons.folder_open,
        headline: widget.emptyHeadline,
        subtext: widget.emptySubtext,
      );
    }

    final focusedIndex = _hasFocus ? _focusedIndex : null;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: widget.semanticLabel,
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        onFocusChange: (focused) => setState(() => _hasFocus = focused),
        child: KeyedSubtree(
          key: _listKey,
          child: ListView.builder(
            key: const ValueKey('file_tree_list'),
            controller: _scrollController,
            itemExtent: QuarkFileTree.rowExtentOf(context),
            itemCount: items.length,
            findChildIndexCallback: (key) =>
                key is ValueKey<String> ? _indexById[key.value] : null,
            itemBuilder: (context, index) {
              final item = items[index];
              return KeyedSubtree(
                key: ValueKey<String>(item.id),
                child: switch (item) {
                  QuarkFileTreeNode() => QuarkFileTreeRow(
                    node: item,
                    isSelected: item.id == widget.selectedId,
                    isFocused: index == focusedIndex,
                    onTap: () => _tapRow(index, item),
                    onContextMenu: widget.onContextMenu == null
                        ? null
                        : (position) =>
                              widget.onContextMenu!(item.id, position),
                    trailing: widget.trailingBuilder?.call(context, item),
                  ),
                  QuarkFileTreeMessage() => QuarkFileTreeMessageRow(
                    message: item,
                    onRetry: widget.onRetryFolder == null
                        ? null
                        : () => widget.onRetryFolder!(item.parentId),
                  ),
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
