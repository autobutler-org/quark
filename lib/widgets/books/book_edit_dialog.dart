import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_edit.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Edit details, from About this book (#5228): corrects a book's title,
/// authors and series for everyone who can see it, and never its file.
///
/// The package's [QuarkBookEditDialog] draws the form; this fetches what the
/// book itself says, saves through [controller], asks before the corrections
/// are dropped, and stays open with what was typed when the Quark refuses.
class BookEditDialog extends StatefulWidget {
  /// Edits [book] through [controller].
  const BookEditDialog({
    required this.controller,
    required this.book,
    super.key,
  });

  /// Opens the form for [book].
  static Future<void> show(
    BuildContext context,
    BooksController controller,
    Book book,
  ) => showDialog<void>(
    context: context,
    builder: (_) => BookEditDialog(controller: controller, book: book),
  );

  /// Fetches and saves the details, and knows the library's names.
  final BooksController controller;

  /// The book to correct.
  final Book book;

  @override
  State<BookEditDialog> createState() => _BookEditDialogState();
}

class _BookEditDialogState extends State<BookEditDialog> {
  BookEdit? _edit;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final edit = await widget.controller.getEdit(widget.book);
      if (mounted) setState(() => _edit = edit);
    } catch (e) {
      if (mounted) {
        setState(() => _error = Errors.message(e, "load this book's details"));
      }
    }
  }

  Future<void> _run(Future<void> Function() change, String action) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await change();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = Errors.message(e, action);
        });
      }
    }
  }

  Future<void> _useOwn() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ConfirmDeleteDialog(
        title: "Use the book's own details?",
        body:
            'This drops every correction to the title, authors and series, '
            'for everyone who can see the book.',
        keyPrefix: 'book_use_own',
        confirmLabel: 'Use its own',
        destructive: false,
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      ),
    );
    if (confirmed != true) return;
    await _run(
      () => widget.controller.dropAboutEdit(widget.book),
      "use the book's own details",
    );
  }

  @override
  Widget build(BuildContext context) => QuarkBookEditDialog(
    value: _edit?.current,
    own: _edit?.own ?? const BookEditValue(),
    knownAuthors: widget.controller.authorNames,
    knownSeries: widget.controller.seriesNames,
    isSaving: _saving,
    error: _error,
    onSave: (value) => _run(
      () => widget.controller.saveAboutEdit(widget.book, value),
      "save the book's details",
    ),
    onUseOwn: _useOwn,
    onCancel: () => Navigator.of(context).pop(),
  );
}
