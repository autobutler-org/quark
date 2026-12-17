import 'package:material_ui/material_ui.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks for a reading style's name, to save the current settings as a new
/// style or rename an existing saved style (#4863), and stays open until
/// [onSave] finishes.
///
/// The package's [QuarkNameDialog] draws it; this holds the request in flight
/// and its failure, worded by [Errors.message]. Names are 1 to
/// [ReaderStyle.maxNameLength] characters.
///
/// Key prefixes: [QuarkNameDialog]'s `name_dialog_field`,
/// `name_dialog_cancel` and `name_dialog_submit`.
class ReaderStyleNameDialog extends StatefulWidget {
  /// A dialog titled [title] whose submit button reads [submitLabel].
  const ReaderStyleNameDialog({
    required this.title,
    required this.submitLabel,
    required this.action,
    required this.onSave,
    this.initialName = '',
    super.key,
  });

  /// Shows the dialog and answers whether [onSave] finished, false when
  /// canceled.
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
        builder: (_) => ReaderStyleNameDialog(
          title: title,
          submitLabel: submitLabel,
          action: action,
          onSave: onSave,
          initialName: initialName,
        ),
      ) ??
      false;

  /// Dialog heading, such as "Save this as a style" or "Rename style".
  final String title;

  /// Submit button label, such as "Save" or "Rename".
  final String submitLabel;

  /// Bare verb phrase passed to [Errors.message] if saving fails.
  final String action;

  /// Saves the trimmed name; throws when saving fails or the name is taken.
  final Future<void> Function(String name) onSave;

  /// Initial value shown in the text field.
  final String initialName;

  @override
  State<ReaderStyleNameDialog> createState() => _ReaderStyleNameDialogState();
}

class _ReaderStyleNameDialogState extends State<ReaderStyleNameDialog> {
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
      label: 'Style name',
      submitLabel: widget.submitLabel,
      initialName: widget.initialName,
      maxLength: ReaderStyle.maxNameLength,
      isSubmitting: _saving,
      error: error == null ? null : Errors.message(error, widget.action),
      onSubmit: _submit,
      onCancel: () => Navigator.of(context).pop(false),
    );
  }
}
