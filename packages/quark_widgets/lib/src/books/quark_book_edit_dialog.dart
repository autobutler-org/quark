// cspell:ignore Atuan

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/book_edit_value.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_edit_dialog/book_edit_cover.dart';
import 'quark_book_edit_dialog/book_edit_field.dart';

/// Edit details (#5228): a form that corrects a book's title, authors, one
/// per line, series and number in the series. The book's file is never
/// changed, which is why a field that differs from it says what the book
/// itself says.
///
/// [value] is what the form starts with, and null while it is on its way:
/// the form waits behind a loader, or shows [error] in its place. Once it
/// came, [error] shows under the fields. The form keeps what was typed
/// however the other inputs change.
///
/// The authors and the series suggest [knownAuthors] and [knownSeries] that
/// hold what is being typed, at most [maxSuggestions], so a second spelling
/// of a name the library has is not made by accident.
///
/// With [onChangeCover] the form has the cover too (#5229), drawn by
/// [coverBuilder] as it will look: the caller asks for the picture, holds it
/// until **Save**, and passes [onUseOwnCover] when there is a chosen one to
/// drop. The caller sets [returnsToOwnCover] once it is to be dropped, and the
/// form says the book's own comes back.
///
/// **Use the book's own details** is there when [value] differs from [own].
/// It does not close itself, and asks nothing: the caller does both.
///
/// Key prefixes: `book_edit_title`, `book_edit_authors`,
/// `book_edit_series` and `book_edit_number` on the fields, each with
/// `_own` for what the book says; `book_edit_cover`,
/// `book_edit_change_cover`, `book_edit_use_own_cover` and
/// `book_edit_own_cover_note`; `book_edit_<field>_suggestion_<index>`;
/// `book_edit_loading`, `book_edit_error`, `book_edit_use_own`,
/// `book_edit_cancel` and `book_edit_save`.
///
/// ```dart
/// QuarkBookEditDialog(
///   value: const BookEditValue(title: 'The Tombs of Atuan'),
///   own: const BookEditValue(title: 'Unknown'),
///   onSave: save,
///   onUseOwn: useOwn,
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class QuarkBookEditDialog extends StatefulWidget {
  /// A form starting with [value].
  const QuarkBookEditDialog({
    required this.value,
    required this.own,
    required this.onSave,
    required this.onUseOwn,
    required this.onCancel,
    this.knownAuthors = const [],
    this.knownSeries = const [],
    this.isSaving = false,
    this.error,
    this.coverBuilder,
    this.onChangeCover,
    this.onUseOwnCover,
    this.returnsToOwnCover = false,
    super.key,
  });

  /// The most suggestions under a field.
  static const int maxSuggestions = 4;

  /// The book's details as they read now; null until they came.
  final BookEditValue? value;

  /// What the book itself says.
  final BookEditValue own;

  /// The authors already in the library.
  final List<String> knownAuthors;

  /// The series already in the library.
  final List<String> knownSeries;

  /// Whether a change is being saved, which holds the form still.
  final bool isSaving;

  /// Why loading or saving failed, composed by the caller; null when it did
  /// not.
  final String? error;

  /// Called by **Save** with every field as it should read.
  final ValueChanged<BookEditValue> onSave;

  /// Called by **Use the book's own details**.
  final VoidCallback onUseOwn;

  /// Called by **Cancel**.
  final VoidCallback onCancel;

  /// Builds the cover as it will look; null draws the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called by **Change cover**; null leaves the cover out of the form.
  final VoidCallback? onChangeCover;

  /// Called by **Use the book's own cover**; null when there is no chosen
  /// cover to drop.
  final VoidCallback? onUseOwnCover;

  /// Whether saving drops the chosen cover.
  final bool returnsToOwnCover;

  @override
  State<QuarkBookEditDialog> createState() => _QuarkBookEditDialogState();
}

class _QuarkBookEditDialogState extends State<QuarkBookEditDialog> {
  final _title = TextEditingController();
  final _authors = TextEditingController();
  final _series = TextEditingController();
  final _number = TextEditingController();
  late final _fields = Listenable.merge([_title, _authors, _series, _number]);

  @override
  void initState() {
    super.initState();
    _fill();
  }

  @override
  void didUpdateWidget(QuarkBookEditDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value == null) _fill();
  }

  void _fill() {
    final value = widget.value;
    if (value == null) return;
    _title.text = value.title;
    _authors.text = value.authors.join('\n');
    _series.text = value.series;
    _number.text = value.seriesNumberText;
  }

  @override
  void dispose() {
    for (final c in [_title, _authors, _series, _number]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _authorNames => [
    for (final line in _authors.text.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  /// The number typed, 0 for none, or null when it is not one.
  double? get _seriesNumber {
    final text = _number.text.trim().replaceAll(',', '.');
    if (text.isEmpty) return 0;
    final number = double.tryParse(text);
    return number != null && number.isFinite && number >= 0 ? number : null;
  }

  BookEditValue get _typed {
    final series = _series.text.trim();
    return BookEditValue(
      title: _title.text.trim(),
      authors: _authorNames,
      series: series,
      seriesNumber: series.isEmpty ? 0 : _seriesNumber ?? 0,
    );
  }

  /// Where the line being typed in the authors starts and ends.
  (int, int) get _authorLine {
    final text = _authors.text;
    final at = _authors.selection.isValid
        ? _authors.selection.extentOffset
        : text.length;
    final end = text.indexOf('\n', at);
    return (
      at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1,
      end < 0 ? text.length : end,
    );
  }

  /// The [known] names that hold [typed], leaving out the ones in [taken].
  List<String> _matching(
    List<String> known,
    String typed, [
    Iterable<String> taken = const [],
  ]) {
    final query = typed.trim().toLowerCase();
    if (query.isEmpty) return const [];
    return [
      for (final name in known)
        if (name != typed.trim() &&
            name.toLowerCase().contains(query) &&
            !taken.contains(name))
          name,
    ].take(QuarkBookEditDialog.maxSuggestions).toList();
  }

  void _pickAuthor(String name) {
    final (start, end) = _authorLine;
    _authors.value = TextEditingValue(
      text: _authors.text.replaceRange(start, end, name),
      selection: TextSelection.collapsed(offset: start + name.length),
    );
  }

  void _pickSeries(String name) => _series.value = TextEditingValue(
    text: name,
    selection: TextSelection.collapsed(offset: name.length),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _fields,
    builder: (context, _) {
      final tokens = QuarkTokens.of(context);
      final value = widget.value;
      final own = widget.own;
      final typed = _typed;
      final idle = !widget.isSaving;
      final error = widget.error;
      final number = _seriesNumber;
      final canSave =
          idle && value != null && typed.title.isNotEmpty && number != null;
      final (lineStart, lineEnd) = _authorLine;

      return AlertDialog(
        scrollable: true,
        title: const Text('Edit details'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingMd,
            children: [
              if (value == null && error == null)
                const Center(
                  key: ValueKey('book_edit_loading'),
                  child: QuarkLoader(size: 20),
                ),
              if (value != null) ...[
                Text(
                  'This changes how the book is shown to everyone who can '
                  'see it. The file stays as it is.',
                  style: TextStyle(color: tokens.secondaryForeground),
                ),
                if (widget.onChangeCover case final change?)
                  BookEditCover(
                    title: typed.title,
                    author: typed.authors.join(', '),
                    coverBuilder: widget.coverBuilder,
                    returnsToOwn: widget.returnsToOwnCover,
                    onChange: idle ? change : null,
                    onUseOwn: idle ? widget.onUseOwnCover : null,
                  ),
                BookEditField(
                  name: 'title',
                  label: 'Title',
                  controller: _title,
                  enabled: idle,
                  error: typed.title.isEmpty ? 'A book needs a title.' : null,
                  own: typed.title == own.title ? null : own.title,
                ),
                BookEditField(
                  name: 'authors',
                  label: 'Authors',
                  helper: 'One on each line',
                  controller: _authors,
                  enabled: idle,
                  maxLines: 5,
                  own: listEquals(typed.authors, own.authors)
                      ? null
                      : own.authors.join(', '),
                  suggestions: _matching(
                    widget.knownAuthors,
                    _authors.text.substring(lineStart, lineEnd),
                    typed.authors,
                  ),
                  onSuggestion: _pickAuthor,
                ),
                BookEditField(
                  name: 'series',
                  label: 'Series',
                  controller: _series,
                  enabled: idle,
                  own: typed.series == own.series ? null : own.series,
                  suggestions: _matching(widget.knownSeries, _series.text),
                  onSuggestion: _pickSeries,
                ),
                BookEditField(
                  name: 'number',
                  label: 'Number in the series',
                  controller: _number,
                  enabled: idle && typed.series.isNotEmpty,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  error: number == null
                      ? 'Use a number, such as 2 or 2.5.'
                      : null,
                  own: typed.seriesNumber == own.seriesNumber
                      ? null
                      : own.seriesNumberText,
                ),
                if (value != own)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const ValueKey('book_edit_use_own'),
                      onPressed: idle ? widget.onUseOwn : null,
                      child: const Text("Use the book's own details"),
                    ),
                  ),
              ],
              if (error != null)
                Text(
                  error,
                  key: const ValueKey('book_edit_error'),
                  style: TextStyle(color: tokens.error),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('book_edit_cancel'),
            onPressed: idle ? widget.onCancel : null,
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('book_edit_save'),
            onPressed: canSave ? () => widget.onSave(typed) : null,
            child: widget.isSaving
                ? const QuarkLoader(size: 20)
                : const Text('Save'),
          ),
        ],
      );
    },
  );
}
