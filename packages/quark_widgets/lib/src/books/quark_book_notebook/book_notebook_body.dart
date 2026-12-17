import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../models/book_notebook_entry.dart';
import '../../theme/quark_tokens.dart';
import 'book_notebook_chapter_header.dart';
import 'book_notebook_empty_state.dart';
import 'book_notebook_error_state.dart';
import 'book_notebook_export_bar.dart';
import 'book_notebook_filter_bar.dart';
import 'book_notebook_row.dart';

/// The inside of `QuarkBookNotebook`: filter chips, marks grouped by chapter
/// with inline note editing, loading/empty/error states, and export actions
/// (#4871).
///
/// Stateful only for the single shared [TextEditingController] used while a
/// row's note is edited in place.
class BookNotebookBody extends StatefulWidget {
  /// Creates the notebook panel body.
  const BookNotebookBody({
    required this.entries,
    required this.filter,
    required this.onFilterChanged,
    required this.onSelect,
    required this.onRemove,
    required this.onEditNote,
    this.onSaveToFile,
    this.onCopyAll,
    this.isLoading = false,
    this.isSaving = false,
    this.error,
    this.onRetry,
    this.maxNoteLength = 10000,
    super.key,
  });

  /// All marks in the book, in reading order.
  final List<BookNotebookEntry> entries;

  /// Active filter chip.
  final BookNotebookFilter filter;

  /// Called when a filter chip is tapped.
  final ValueChanged<BookNotebookFilter> onFilterChanged;

  /// Called when an anchored mark row is tapped.
  final ValueChanged<BookNotebookEntry> onSelect;

  /// Called when a mark's remove button is tapped.
  final ValueChanged<BookNotebookEntry> onRemove;

  /// Called with the entry and trimmed note text when inline editing saves.
  final void Function(BookNotebookEntry entry, String note) onEditNote;

  /// Called when Save as a file is tapped; null omits the button.
  final VoidCallback? onSaveToFile;

  /// Called when Copy all is tapped; null omits the button.
  final VoidCallback? onCopyAll;

  /// Whether the marks list is currently loading.
  final bool isLoading;

  /// Whether saving the exported file is currently in progress.
  final bool isSaving;

  /// Caller-supplied user-facing error message, or null when no error.
  final String? error;

  /// Called when Retry is tapped in the error state.
  final VoidCallback? onRetry;

  /// Maximum character count accepted when editing a note in place.
  final int maxNoteLength;

  @override
  State<BookNotebookBody> createState() => _BookNotebookBodyState();
}

class _BookNotebookBodyState extends State<BookNotebookBody> {
  final TextEditingController _noteController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  String? _editingId;

  @override
  void didUpdateWidget(covariant BookNotebookBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final editing = _editingId;
    if (editing != null && !widget.entries.any((e) => e.id == editing)) {
      _editingId = null;
    }
    if (oldWidget.filter != widget.filter && _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _noteController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _startEdit(BookNotebookEntry entry) {
    _noteController.text = entry.note;
    _noteController.selection = TextSelection.collapsed(
      offset: _noteController.text.length,
    );
    setState(() => _editingId = entry.id);
  }

  void _cancelEdit() => setState(() => _editingId = null);

  void _saveEdit(BookNotebookEntry entry) {
    final trimmed = _noteController.text.trim();
    setState(() => _editingId = null);
    widget.onEditNote(entry, trimmed);
  }

  String _emptyMessageFor(BookNotebookFilter filter) => switch (filter) {
    BookNotebookFilter.all => 'Nothing marked yet',
    BookNotebookFilter.bookmarks => 'No bookmarks yet',
    BookNotebookFilter.highlights => 'No highlights yet',
    BookNotebookFilter.notes => 'No notes yet',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final filtered = [
      for (final entry in widget.entries)
        if (entry.matchesFilter(widget.filter)) entry,
    ];
    final items = <Object>[];
    String? lastChapter;
    for (final entry in filtered) {
      final heading = entry.chapterTitle.trim().isEmpty
          ? 'Marks'
          : entry.chapterTitle.trim();
      if (heading != lastChapter) {
        items.add(heading);
        lastChapter = heading;
      }
      items.add(entry);
    }

    final Widget? statusView;
    if (widget.isLoading && widget.entries.isEmpty) {
      statusView = const Center(child: QuarkLoader());
    } else if (error != null) {
      statusView = BookNotebookErrorState(
        message: error,
        onRetry: widget.onRetry,
      );
    } else if (widget.entries.isEmpty) {
      statusView = const BookNotebookEmptyState(message: 'Nothing marked yet');
    } else if (filtered.isEmpty) {
      statusView = BookNotebookEmptyState(
        message: _emptyMessageFor(widget.filter),
      );
    } else {
      statusView = null;
    }

    Widget buildItem(BuildContext context, int index) {
      final item = items[index];
      if (item is String) {
        return BookNotebookChapterHeader(title: item);
      }
      final entry = item as BookNotebookEntry;
      return BookNotebookRow(
        entry: entry,
        isEditing: _editingId == entry.id,
        noteController: _noteController,
        maxNoteLength: widget.maxNoteLength,
        onSelect: () => widget.onSelect(entry),
        onStartEdit: () => _startEdit(entry),
        onSaveEdit: () => _saveEdit(entry),
        onCancelEdit: _cancelEdit,
        onRemove: () => widget.onRemove(entry),
      );
    }

    final showExport = widget.onSaveToFile != null || widget.onCopyAll != null;
    final canExport =
        !widget.isLoading && error == null && widget.entries.isNotEmpty;
    final filterBar = BookNotebookFilterBar(
      selected: widget.filter,
      onSelected: widget.onFilterChanged,
    );
    final exportBar = showExport
        ? BookNotebookExportBar(
            enabled: canExport,
            isSaving: widget.isSaving,
            onCopyAll: widget.onCopyAll,
            onSaveToFile: widget.onSaveToFile,
          )
        : null;
    final divider = Divider(height: 1, thickness: 1, color: tokens.border);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 260) {
          return CustomScrollView(
            controller: _scrollController,
            slivers: [
              SliverToBoxAdapter(child: filterBar),
              if (exportBar != null) SliverToBoxAdapter(child: exportBar),
              SliverToBoxAdapter(child: divider),
              if (statusView != null)
                SliverToBoxAdapter(child: statusView)
              else
                SliverPadding(
                  padding: EdgeInsets.only(bottom: tokens.spacingMd),
                  sliver: SliverList.builder(
                    itemCount: items.length,
                    itemBuilder: buildItem,
                  ),
                ),
            ],
          );
        }
        final content =
            statusView ??
            ListView.builder(
              controller: _scrollController,
              padding: EdgeInsets.only(bottom: tokens.spacingMd),
              itemCount: items.length,
              itemBuilder: buildItem,
            );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            filterBar,
            ?exportBar,
            divider,
            Expanded(child: content),
          ],
        );
      },
    );
  }
}
