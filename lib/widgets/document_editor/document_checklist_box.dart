import 'package:flutter_quill/flutter_quill.dart';
import 'package:material_ui/material_ui.dart';

/// A checklist item's box in the Docs editor: flutter_quill's own, with the
/// pointing hand over it while it can be ticked.
///
/// flutter_quill draws the box on an `InkWell` with no cursor of its own, which
/// is the arrow in the desktop apps (#5717). A region laid over the box answers
/// for the cursor and lets every click through to it.
class DocumentChecklistBox extends StatelessWidget {
  /// Creates the box for the checklist line [config] describes.
  const DocumentChecklistBox({required this.config, super.key});

  /// What flutter_quill hands a line's leading widget. It has to be a checklist
  /// line's, the only kind with a [LeadingConfig.lineSize].
  final LeadingConfig config;

  @override
  Widget build(BuildContext context) {
    final size = config.lineSize!;
    final enabled = config.enabled ?? false;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        QuillCheckboxPoint(
          size: size,
          value: config.value,
          enabled: enabled,
          onChanged: config.onCheckboxTap,
          uiBuilder: config.uiBuilder,
        ),
        if (enabled)
          // Where flutter_quill puts the box inside the line's indent.
          Positioned.fill(
            child: Container(
              alignment: AlignmentDirectional.centerEnd,
              padding: EdgeInsetsDirectional.only(end: size / 2),
              child: SizedBox.square(
                dimension: size,
                child: const MouseRegion(
                  cursor: SystemMouseCursors.click,
                  hitTestBehavior: HitTestBehavior.translucent,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
