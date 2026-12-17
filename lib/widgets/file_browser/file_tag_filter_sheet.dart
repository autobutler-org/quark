import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tags_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Chooses tags to filter the Files listing (#337): a [FileTagFilterPicker] in
/// a bottom sheet over [controller].
///
/// Tapping a tag toggles it on [controller] and notifies [onFilterChanged] so
/// the Files page reloads its matching files behind the sheet.
class FileTagFilterSheet extends StatelessWidget {
  /// Creates the sheet body over [controller].
  const FileTagFilterSheet({
    required this.controller,
    required this.onFilterChanged,
    this.onManageTags,
    super.key,
  });

  /// Shows the picker in a sheet titled "Filter by tags", loading the
  /// account's tags first when they have not been loaded yet.
  static Future<void> show(
    BuildContext context, {
    required FileTagsController controller,
    required VoidCallback onFilterChanged,
    VoidCallback? onManageTags,
  }) {
    if (!controller.hasLoaded) controller.load();
    return showQuarkSheet<void>(
      context,
      title: 'Filter by tags',
      builder: (_) => FileTagFilterSheet(
        controller: controller,
        onFilterChanged: onFilterChanged,
        onManageTags: onManageTags,
      ),
    );
  }

  /// The account's tags and active filter selection.
  final FileTagsController controller;

  /// Called after any tag is selected or deselected.
  final VoidCallback onFilterChanged;

  /// Opens the sheet to rename or remove tags. Null omits the button.
  final VoidCallback? onManageTags;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final error = controller.error;
      return FileTagFilterPicker(
        tags: controller.tagItems,
        selectedTagIds: {for (final id in controller.selectedTagIds) '$id'},
        isLoading: !controller.hasLoaded,
        error: error == null || controller.hasLoaded
            ? null
            : Errors.fileTag(error, 'load your tags'),
        onTagToggled: (tag, selected) {
          controller.setFilterTag(int.parse(tag.id), selected);
          onFilterChanged();
        },
        onManageTags: onManageTags,
      );
    },
  );
}
