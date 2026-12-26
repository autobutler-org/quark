import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens [ChatManageAreasSheet] in a [QuarkSheet] so a channel manager can
/// create, rename, reorder and delete household areas (#3560, #5536).
Future<void> showChatManageAreasSheet(
  BuildContext context, {
  required ChatController controller,
}) {
  controller.clearSaveError();
  return showQuarkSheet<void>(
    context,
    title: 'Household areas',
    sidePanelOnWide: true,
    builder: (_) => ChatManageAreasSheet(controller: controller),
  );
}

/// Hosts `QuarkManageAreasList` over [controller], opening `QuarkNameDialog` to
/// create or rename an area and `ConfirmDeleteDialog` before deleting one (#5536).
class ChatManageAreasSheet extends StatelessWidget {
  /// Creates the management sheet body around [controller].
  const ChatManageAreasSheet({required this.controller, super.key});

  /// The active chat controller.
  final ChatController controller;

  /// Plain-language confirmation copy shown before deleting an area (#5536).
  static const String deleteConfirmationCopy =
      'Channels in this area are not deleted; they move back to the main list.';

  Future<void> _openNameDialog(
    BuildContext context, {
    required String title,
    required String submitLabel,
    String initialName = '',
    required Future<bool> Function(String name) save,
    required String action,
  }) async {
    controller.clearSaveError();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: controller,
        builder: (dialogContext, _) {
          final err = controller.saveError;
          return QuarkNameDialog(
            title: title,
            label: 'Area name',
            submitLabel: submitLabel,
            initialName: initialName,
            maxLength: ChatController.maxAreaNameLength,
            isSubmitting: controller.isSaving,
            error: err == null ? null : Errors.chatArea(err, action),
            onSubmit: (name) async {
              final ok = await save(name);
              if (ok && dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
            onCancel: () => Navigator.of(dialogContext).pop(),
          );
        },
      ),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    ChatChannelAreaItem area,
  ) async {
    final areaId = int.tryParse(area.id);
    if (areaId == null) return;
    controller.clearSaveError();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Delete ${area.name}?',
        body: deleteConfirmationCopy,
        keyPrefix: 'delete_chat_area',
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed == true) {
      await controller.deleteArea(areaId);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final err = controller.saveError;
      return QuarkManageAreasList(
        areas: controller.areaItems,
        isBusy: controller.isSaving,
        error: err == null ? null : Errors.chatArea(err, 'update areas'),
        onCreate: () => _openNameDialog(
          context,
          title: 'New area',
          submitLabel: 'Create',
          action: 'create the area',
          save: (name) async => (await controller.createArea(name)) != null,
        ),
        onRename: (area) {
          final id = int.tryParse(area.id);
          if (id == null) return;
          _openNameDialog(
            context,
            title: 'Rename ${area.name}',
            submitLabel: 'Save',
            initialName: area.name,
            action: 'rename the area',
            save: (name) => controller.renameArea(id, name),
          );
        },
        onMoveUp: (id) {
          final parsed = int.tryParse(id);
          if (parsed != null) controller.moveArea(parsed, -1);
        },
        onMoveDown: (id) {
          final parsed = int.tryParse(id);
          if (parsed != null) controller.moveArea(parsed, 1);
        },
        onDelete: (area) => _confirmDelete(context, area),
      );
    },
  );
}
