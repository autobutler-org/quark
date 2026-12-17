import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tags_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Manages the account's file tags (#337): a [PhotoTagList] over [controller]
/// in a bottom sheet, with rename and remove actions worded for files and
/// folders.
///
/// Keys: the list's prefixes, `file_tags_manage_error` on a removal failure,
/// `file_tag_remove_confirm` on the removal confirmation button.
class FileTagsManageSheet extends StatefulWidget {
  /// Creates the sheet body over [controller].
  const FileTagsManageSheet({
    required this.controller,
    this.onChanged,
    super.key,
  });

  /// Shows the account's tags in a sheet titled "Your tags". [onChanged] is
  /// called after a tag is renamed or removed.
  static Future<void> show(
    BuildContext context, {
    required FileTagsController controller,
    VoidCallback? onChanged,
  }) {
    if (!controller.hasLoaded) controller.load();
    return showQuarkSheet<void>(
      context,
      title: 'Your tags',
      builder: (_) =>
          FileTagsManageSheet(controller: controller, onChanged: onChanged),
    );
  }

  /// The account's tags and mutations.
  final FileTagsController controller;

  /// Called after a tag is renamed or removed.
  final VoidCallback? onChanged;

  @override
  State<FileTagsManageSheet> createState() => _FileTagsManageSheetState();
}

class _FileTagsManageSheetState extends State<FileTagsManageSheet> {
  String? _error;

  void _clearError() {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _rename(PhotoTagItem tag) async {
    _clearError();
    var saving = false;
    Object? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => QuarkNameDialog(
          title: 'Rename tag',
          label: 'Tag name',
          submitLabel: 'Save',
          initialName: tag.name,
          isSubmitting: saving,
          error: error == null ? null : Errors.fileTag(error, 'rename the tag'),
          onCancel: () => Navigator.of(dialogContext).pop(),
          onSubmit: (name) async {
            if (name == tag.name) {
              Navigator.of(dialogContext).pop();
              return;
            }
            setDialogState(() {
              saving = true;
              error = null;
            });
            final failure = await widget.controller.rename(
              int.parse(tag.id),
              name,
            );
            if (failure == null) {
              widget.onChanged?.call();
              if (dialogContext.mounted) Navigator.of(dialogContext).pop();
            } else if (dialogContext.mounted) {
              setDialogState(() {
                saving = false;
                error = failure;
              });
            }
          },
        ),
      ),
    );
  }

  Future<void> _remove(PhotoTagItem tag) async {
    _clearError();
    final confirmed = await confirmAction(
      context,
      title: 'Remove the tag "${tag.name}"?',
      message:
          'It comes off every file and folder that has it. Your files stay '
          'as they are.',
      confirmLabel: 'Remove',
      keyPrefix: 'file_tag_remove',
      destructive: true,
    );
    if (confirmed != true) return;
    final failure = await widget.controller.remove(int.parse(tag.id));
    if (failure == null) {
      widget.onChanged?.call();
    } else if (mounted) {
      setState(() => _error = Errors.fileTag(failure, 'remove the tag'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final actionError = _error;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final loadError = widget.controller.error;
        final list = PhotoTagList(
          tags: widget.controller.tagItems,
          isLoading: !widget.controller.hasLoaded,
          error: loadError == null || widget.controller.hasLoaded
              ? null
              : Errors.fileTag(loadError, 'load your tags'),
          itemSingular: 'item',
          itemPlural: 'items',
          emptyText:
              "No tags yet. Open a file's menu and choose Tags to add one.",
          onRename: _rename,
          onRemove: _remove,
        );
        if (actionError == null) return list;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              actionError,
              key: const ValueKey('file_tags_manage_error'),
              style: TextStyle(color: tokens.error),
            ),
            SizedBox(height: tokens.spacingSm),
            list,
          ],
        );
      },
    );
  }
}
