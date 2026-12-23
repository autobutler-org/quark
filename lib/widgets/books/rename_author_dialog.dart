import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_group_controller.dart';
import 'package:quark/models/author_rename.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Rename author, from an author's page (#5230): asks for the new name, says
/// when it is one the library already has and how many books would move, and
/// stays open with what was typed when the Quark refuses.
///
/// The package's [QuarkNameDialog] draws it.
///
/// Key prefixes: [QuarkNameDialog]'s `name_dialog_field`,
/// `name_dialog_notice`, `name_dialog_cancel` and `name_dialog_submit`.
class RenameAuthorDialog extends StatefulWidget {
  /// Renames the author [controller] shows.
  const RenameAuthorDialog({required this.controller, super.key});

  /// The longest name to type. The Quark takes 512 bytes, and a character is
  /// at most 4.
  static const int maxLength = 128;

  /// Shows the dialog, and answers the new name and what the rename did; null
  /// when nothing was renamed.
  static Future<({String to, AuthorRename done})?> show(
    BuildContext context,
    BookGroupController controller,
  ) => showDialog<({String to, AuthorRename done})>(
    context: context,
    builder: (_) => RenameAuthorDialog(controller: controller),
  );

  /// Knows the author and the library's names, and renames.
  final BookGroupController controller;

  @override
  State<RenameAuthorDialog> createState() => _RenameAuthorDialogState();
}

class _RenameAuthorDialogState extends State<RenameAuthorDialog> {
  bool _saving = false;
  Object? _error;

  String? _notice(String typed) {
    final author = widget.controller.authorToJoin(typed);
    if (author == null) return null;
    final count = widget.controller.books.length;
    final books = count == 1 ? '1 book' : '$count books';
    return '$author is already an author. This moves $books there.';
  }

  Future<void> _submit(String typed) async {
    final to = BookGroupController.tidyName(typed);
    if (to == widget.controller.name) return Navigator.of(context).pop();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final done = await widget.controller.rename(to);
      if (mounted) Navigator.of(context).pop((to: to, done: done));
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
      title: 'Rename author',
      label: 'Author',
      submitLabel: 'Rename',
      initialName: widget.controller.name,
      maxLength: RenameAuthorDialog.maxLength,
      isSubmitting: _saving,
      error: error == null ? null : Errors.message(error, 'rename the author'),
      notice: _notice,
      onSubmit: _submit,
      onCancel: () => Navigator.of(context).pop(),
    );
  }
}
