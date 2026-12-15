import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/slides/toolbar/slide_choice_menu_item.dart';
import 'package:quark/widgets/slides/toolbar/slide_toolbar_actions.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The slide editor's toolbar along the bottom of a phone (#4230), where a
/// thumb reaches: "Text" arms the text tool, "Image" and "Shape" open menus
/// of picture sources and shape kinds, "Layout" opens the slide's layout
/// picker through [onOpenLayout], and "Undo" takes back the last edit.
///
/// The rest of the wide toolbar — lines, tables, charts, formatting — is in
/// the bar's More menu (`SlideEditorMoreMenu`). A view-only presentation
/// draws every control disabled.
///
/// It listens to [controller] and its tools, so an armed tool shows as on.
///
/// Key prefixes: the [QuarkBottomToolbar]'s, with the ids `slide_text`,
/// `slide_image`, `slide_shape`, `slide_layout` and `slide_undo`; the menu
/// rows keep the keys the wide tool row gives them.
class SlidePhoneBottomToolbar extends StatelessWidget {
  /// The toolbar for [controller].
  const SlidePhoneBottomToolbar({
    required this.controller,
    required this.onImageFromDevice,
    required this.onImageFromQuark,
    required this.onOpenLayout,
    super.key,
  });

  /// The open presentation.
  final SlideEditorController controller;

  /// Picks a picture on this device to insert.
  final VoidCallback onImageFromDevice;

  /// Picks a picture on the Quark to insert.
  final VoidCallback onImageFromQuark;

  /// Opens the selected slide's layout picker.
  final VoidCallback onOpenLayout;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      controller,
      controller.tools,
      AppSettings.instance.apps,
    ]),
    builder: (context, _) {
      final actions = SlideToolbarActions(
        controller,
        onImageFromDevice: onImageFromDevice,
        onImageFromQuark: onImageFromQuark,
      );
      final edit = !controller.isReadOnly;
      final text = actions.text;
      return QuarkBottomToolbar(
        items: [
          QuarkBottomToolbarItem(
            id: 'slide_text',
            icon: QuarkIcons.text_box,
            label: 'Text',
            tooltip: text.label,
            selected: text.selected ?? false,
            onPressed: edit ? text.onSelected : null,
          ),
          QuarkBottomToolbarItem(
            id: 'slide_image',
            icon: QuarkIcons.add_image,
            label: 'Image',
            tooltip: 'Add a picture',
            menuChildren: [
              if (edit)
                for (final c in actions.imageSources)
                  SlideChoiceMenuItem(choice: c),
            ],
          ),
          QuarkBottomToolbarItem(
            id: 'slide_shape',
            icon: QuarkIcons.shapes,
            label: 'Shape',
            tooltip: 'Draw a shape',
            selected: actions.shapeToolActive,
            menuChildren: [
              if (edit)
                for (final c in actions.shapes) SlideChoiceMenuItem(choice: c),
            ],
          ),
          QuarkBottomToolbarItem(
            id: 'slide_layout',
            icon: QuarkIcons.slide_layout,
            label: 'Layout',
            tooltip: 'Slide layout',
            onPressed: edit ? onOpenLayout : null,
          ),
          QuarkBottomToolbarItem(
            id: 'slide_undo',
            icon: QuarkIcons.undo,
            label: 'Undo',
            onPressed: controller.canUndo ? controller.undo : null,
          ),
        ],
      );
    },
  );
}
