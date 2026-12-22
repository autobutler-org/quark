import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_edit.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/thumbnail_cache_config.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Edit details, from About this book (#5228): corrects a book's title,
/// authors and series for everyone who can see it, and never its file.
///
/// The package's [QuarkBookEditDialog] draws the form; this fetches what the
/// book itself says, holds a picture chosen as the cover (#5229) until
/// **Save**, saves through [controller], asks before the corrections are
/// dropped, and stays open with what was typed when the Quark refuses.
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
  Uint8List? _picture;
  bool _dropCover = false;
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

  Future<void> _pickCover() async {
    try {
      final picture = await widget.controller.pickCover();
      if (picture == null || !mounted) return;
      setState(() {
        _picture = picture;
        _dropCover = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = Errors.bookCover(e, 'open that picture'));
      }
    }
  }

  void _useOwnCover() => setState(() {
    _picture = null;
    _dropCover = _edit!.coverVersion.isNotEmpty;
  });

  /// Saves what changed, the cover first: it is the likelier to be refused,
  /// and one saved is not sent again when the rest is retried.
  Future<void> _save(BookEditValue value) => _run(() async {
    final picture = _picture;
    if (picture != null || _dropCover) {
      _edit = picture != null
          ? await widget.controller.saveAboutCover(widget.book, picture)
          : await widget.controller.dropAboutCover(widget.book);
      _picture = null;
      _dropCover = false;
    }
    if (value != _edit!.current) {
      await widget.controller.saveAboutEdit(widget.book, value);
    }
  }, "save the book's details");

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
          _error = Errors.bookCover(e, action);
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
            'This drops every correction to the title, authors, series and '
            'cover, for everyone who can see the book.',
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

  WidgetBuilder? get _coverBuilder {
    final picture = _picture;
    if (picture != null) {
      return (_) => Image.memory(
        picture,
        fit: BoxFit.cover,
        cacheWidth: ThumbnailCacheConfig.memCacheWidth,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }
    final edit = _edit;
    if (_dropCover || edit == null || !edit.hasCover) return null;
    return (_) => BookCoverImage(
      path: widget.book.path,
      serial: widget.book.deviceSerial,
      version: edit.coverVersion,
    );
  }

  bool get _hasChosenCover =>
      _picture != null ||
      (!_dropCover && (_edit?.coverVersion.isNotEmpty ?? false));

  @override
  Widget build(BuildContext context) => QuarkBookEditDialog(
    value: _edit?.current,
    own: _edit?.own ?? const BookEditValue(),
    knownAuthors: widget.controller.authorNames,
    knownSeries: widget.controller.seriesNames,
    isSaving: _saving,
    error: _error,
    coverBuilder: _coverBuilder,
    onChangeCover: _pickCover,
    onUseOwnCover: _hasChosenCover ? _useOwnCover : null,
    returnsToOwnCover: _dropCover,
    onSave: _save,
    onUseOwn: _useOwn,
    onCancel: () => Navigator.of(context).pop(),
  );
}
