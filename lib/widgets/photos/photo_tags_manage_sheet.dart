import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The place to manage the account's tags (#3567): a [PhotoTagList] over
/// [controller] in a bottom sheet, each tag with its count and buttons to
/// rename or remove it.
///
/// Rename asks for the new name in a [QuarkNameDialog] and shows a refusal
/// inline; remove asks first, since it takes the tag off every photo, and
/// shows a failure inline above the list. Both are worded by
/// [Errors.photoTag]. The photos themselves are never touched.
///
/// Keys: the list's prefixes, `photo_tags_manage_error` on a removal
/// failure, the dialog's `name_dialog_field` and `name_dialog_submit`, and
/// `photo_tag_remove_confirm` on the removal's confirm button.
///
/// ```dart
/// PhotoTagsManageSheet.show(
///   context,
///   controller: tags,
///   onChanged: syncFilterWithTags,
/// );
/// ```
class PhotoTagsManageSheet extends StatefulWidget {
  /// Creates the sheet's body over [controller].
  const PhotoTagsManageSheet({
    required this.controller,
    this.onChanged,
    super.key,
  });

  /// Shows the account's tags in a sheet titled "Your tags". [onChanged] is
  /// called after a tag is renamed or removed.
  static Future<void> show(
    BuildContext context, {
    required PhotoTagsController controller,
    VoidCallback? onChanged,
  }) {
    if (!controller.hasLoaded) controller.load();
    return showQuarkSheet<void>(
      context,
      title: 'Your tags',
      builder: (_) =>
          PhotoTagsManageSheet(controller: controller, onChanged: onChanged),
    );
  }

  /// The account's tags and the calls that change them.
  final PhotoTagsController controller;

  /// Called after a tag is renamed or removed.
  final VoidCallback? onChanged;

  @override
  State<PhotoTagsManageSheet> createState() => _PhotoTagsManageSheetState();
}

class _PhotoTagsManageSheetState extends State<PhotoTagsManageSheet> {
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
          error: error == null
              ? null
              : Errors.photoTag(error, 'rename the tag'),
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
          'It comes off every photo that has it. The photos themselves stay '
          'as they are.',
      confirmLabel: 'Remove',
      keyPrefix: 'photo_tag_remove',
      destructive: true,
    );
    if (confirmed != true) return;
    final failure = await widget.controller.remove(int.parse(tag.id));
    if (failure == null) {
      widget.onChanged?.call();
    } else if (mounted) {
      setState(() => _error = Errors.photoTag(failure, 'remove the tag'));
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
              : Errors.photoTag(loadError, 'load your tags'),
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
              key: const ValueKey('photo_tags_manage_error'),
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
