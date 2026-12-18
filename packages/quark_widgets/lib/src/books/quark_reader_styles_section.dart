import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/book_reader_style_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_reader_styles_section/reader_style_chip.dart';

/// The "Styles" section at the top of a book reader's "Text and page" panel
/// (#4863): one-tap style chips for built-in presets and the reader's own
/// saved styles, plus actions to save the current settings as a new style or
/// update the selected saved style after editing a control.
///
/// The widget holds no state of its own: [styles], [selectedId], [isEdited],
/// [isBusy], [atLimit], and [error] are passed in, and every tap reports back
/// through [onSelect], [onSaveAsStyle], [onUpdateSelected], [onRename], and
/// [onDelete].
///
/// Key prefixes: `reader_style_<id>` on each style chip,
/// `reader_style_menu_<id>` on a saved style's menu button,
/// `reader_style_rename_<id>` and `reader_style_delete_<id>` on its menu
/// entries, `reader_style_edited` on the edited indicator,
/// `reader_style_update` on "Update style", and `reader_style_save` on
/// "Save this as a style…".
///
/// ```dart
/// QuarkReaderStylesSection(
///   styles: items,
///   selectedId: controller.selectedStyleId,
///   isEdited: controller.isActiveStyleEdited,
///   onSelect: controller.applyStyle,
///   onSaveAsStyle: promptSaveStyle,
///   onUpdateSelected: controller.canUpdateActiveStyle
///       ? controller.updateActiveStyle
///       : null,
///   onRename: promptRenameStyle,
///   onDelete: confirmDeleteStyle,
/// );
/// ```
class QuarkReaderStylesSection extends StatelessWidget {
  /// Creates the reading styles section.
  const QuarkReaderStylesSection({
    required this.styles,
    required this.onSelect,
    this.selectedId,
    this.isEdited = false,
    this.onSaveAsStyle,
    this.onUpdateSelected,
    this.onRename,
    this.onDelete,
    this.isBusy = false,
    this.atLimit = false,
    this.error,
    this.label = 'Styles',
    super.key,
  });

  /// Minimum height for action buttons in the section.
  static const double actionButtonHeight = 40;

  /// All styles to offer, built-ins followed by the reader's saved styles.
  final List<BookReaderStyleItem> styles;

  /// The id of the currently selected style, or null when none is selected.
  final String? selectedId;

  /// Whether a control was changed after picking [selectedId].
  final bool isEdited;

  /// Called with the id of the style chip tapped.
  final ValueChanged<String> onSelect;

  /// Called when "Save this as a style…" is tapped; null disables the button.
  final VoidCallback? onSaveAsStyle;

  /// Called when "Update style" is tapped; shown only when [isEdited] is true
  /// and this callback is non-null.
  final VoidCallback? onUpdateSelected;

  /// Called with a saved style's id when Rename is chosen from its menu.
  final ValueChanged<String>? onRename;

  /// Called with a saved style's id when Delete is chosen from its menu.
  final ValueChanged<String>? onDelete;

  /// Whether a style save, update or delete is currently in flight.
  final bool isBusy;

  /// Whether the account has reached the maximum number of saved styles.
  final bool atLimit;

  /// User-facing error sentence composed by the caller, if an action failed.
  final String? error;

  /// Heading shown above the style chips.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final showUpdate = isEdited && onUpdateSelected != null;
    final buttonStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, actionButtonHeight)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: tokens.spacingSm,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    label,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (isBusy) const QuarkLoader(size: 16),
              ],
            ),
            TextButton.icon(
              key: const ValueKey('reader_style_save'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, actionButtonHeight),
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingSm,
                  vertical: tokens.spacingXs,
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: isBusy || atLimit ? null : onSaveAsStyle,
              icon: const Icon(QuarkIcons.add, size: 18),
              label: const Text('Save this as a style…'),
            ),
          ],
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: tokens.spacingSm,
            children: [
              for (final item in styles)
                ReaderStyleChip(
                  item: item,
                  selected: item.id == selectedId,
                  edited: item.id == selectedId && isEdited,
                  enabled: !isBusy,
                  onSelect: () => onSelect(item.id),
                  onRename: item.isBuiltIn || onRename == null
                      ? null
                      : () => onRename!(item.id),
                  onDelete: item.isBuiltIn || onDelete == null
                      ? null
                      : () => onDelete!(item.id),
                ),
            ],
          ),
        ),
        if (showUpdate)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const ValueKey('reader_style_update'),
              style: buttonStyle,
              onPressed: isBusy ? null : onUpdateSelected,
              icon: const Icon(QuarkIcons.check, size: 18),
              label: const Text('Update style'),
            ),
          ),
        if (atLimit)
          Text(
            'You have reached the limit of 20 saved styles.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.mutedForeground,
            ),
          ),
        if (error != null)
          Text(
            error!,
            style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
          ),
      ],
    );
  }
}
