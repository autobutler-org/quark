import 'package:flutter_quill/flutter_quill.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The phone's [QuarkFormatBar] wired to a [QuillController]: undo, bold,
/// italic, heading, bulleted list, redo, and Done (#4228).
///
/// Each style button shows whether the caret sits in that style and toggles
/// it, the way the full toolbar's buttons do. It rebuilds with the
/// controller, so the buttons follow the caret and the undo history.
class DocumentFormatBar extends StatelessWidget {
  final QuillController controller;

  /// Leaves edit mode.
  final VoidCallback onDone;

  const DocumentFormatBar({
    required this.controller,
    required this.onDone,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final attributes = controller.getSelectionStyle().attributes;
        bool on(Attribute attribute) =>
            attributes[attribute.key]?.value == attribute.value;
        // Removing a style is the same attribute with a null value, which is
        // what flutter_quill's own toggle buttons send.
        void toggle(Attribute attribute) => controller.formatSelection(
          on(attribute) ? Attribute.clone(attribute, null) : attribute,
        );
        return QuarkFormatBar(
          onUndo: controller.hasUndo ? controller.undo : null,
          onRedo: controller.hasRedo ? controller.redo : null,
          bold: on(Attribute.bold),
          onBold: () => toggle(Attribute.bold),
          italic: on(Attribute.italic),
          onItalic: () => toggle(Attribute.italic),
          heading: on(Attribute.h1),
          onHeading: () => toggle(Attribute.h1),
          list: on(Attribute.ul),
          onList: () => toggle(Attribute.ul),
          onDone: onDone,
        );
      },
    );
  }
}
