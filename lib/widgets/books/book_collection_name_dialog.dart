import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks for a book collection's name, to make one or rename one (#4895),
/// and stays open with what was typed until [onSave] has finished.
///
/// The package's [QuarkNameDialog] draws it; this holds the request in
/// flight and its failure, worded by [Errors.message] — or the Quark's own
/// sentence for a name already taken. Names are 1 to [maxLength]
/// characters, as the Quark allows.
///
/// Key prefixes: [QuarkNameDialog]'s `name_dialog_field`,
/// `name_dialog_cancel` and `name_dialog_submit`.
class BookCollectionNameDialog extends StatefulWidget {
  /// A dialog titled [title] whose button reads [submitLabel].
  const BookCollectionNameDialog({
    required this.title,
    required this.submitLabel,
    required this.action,
    required this.onSave,
    this.initialName = '',
    super.key,
  });

  /// The longest name the Quark takes.
  static const int maxLength = 100;

  /// Shows the dialog and answers whether [onSave] finished, false when the
  /// reader canceled.
  static Future<bool> show(
    BuildContext context, {
    required String title,
    required String submitLabel,
    required String action,
    required Future<void> Function(String name) onSave,
    String initialName = '',
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => BookCollectionNameDialog(
          title: title,
          submitLabel: submitLabel,
          action: action,
          onSave: onSave,
          initialName: initialName,
        ),
      ) ??
      false;

  /// What the dialog is for, such as "New collection".
  final String title;

  /// The submit button's words, such as "Create" or "Rename".
  final String submitLabel;

  /// What a failure couldn't do, as [Errors.message] takes it, such as
  /// `'make the collection'`.
  final String action;

  /// Saves the trimmed name; throws when the Quark refuses it.
  final Future<void> Function(String name) onSave;

  /// The name the field starts with.
  final String initialName;

  @override
  State<BookCollectionNameDialog> createState() =>
      _BookCollectionNameDialogState();
}

class _BookCollectionNameDialogState extends State<BookCollectionNameDialog> {
  bool _saving = false;
  Object? _error;

  Future<void> _submit(String name) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(name);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return QuarkNameDialog(
      title: widget.title,
      label: 'Collection name',
      submitLabel: widget.submitLabel,
      initialName: widget.initialName,
      maxLength: BookCollectionNameDialog.maxLength,
      isSubmitting: _saving,
      error: error == null ? null : Errors.message(error, widget.action),
      onSubmit: _submit,
      onCancel: () => Navigator.of(context).pop(false),
    );
  }
}
