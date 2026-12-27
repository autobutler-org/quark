import 'package:flutter_quill/flutter_quill.dart';
// flutter_quill's IconButtonData.style is still package:flutter/material's ButtonStyle.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as quill_material;
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The formatting toolbar shown above the document in edit mode.
///
/// Always one row high: on a viewport too narrow for every button it scrolls
/// sideways inside a [QuarkToolbarScroller] rather than wrapping (#2770).
///
/// The indent pair reads decrease, then increase, keyed
/// `document_editor_indent_decrease` and `document_editor_indent_increase`.
class DocumentEditorToolbar extends StatelessWidget {
  final QuillController controller;

  /// Replaces Quill's own color picker for the background/highlight button.
  final QuillToolbarColorPickerOnPressedCallback onPickBackgroundColor;

  const DocumentEditorToolbar({
    required this.controller,
    required this.onPickBackgroundColor,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final toolbarTheme = theme.copyWith(
      colorScheme: cs.copyWith(
        onSurface: cs.onSurface,
        surface: cs.surfaceContainer,
        surfaceContainerLow: cs.surfaceContainer,
        surfaceContainer: cs.surfaceContainer,
      ),
      iconTheme: IconThemeData(color: cs.onSurface, size: 16),
      textTheme: theme.textTheme.apply(
        bodyColor: cs.onSurface,
        displayColor: cs.onSurface,
      ),
    );

    final baseOptions = QuillToolbarBaseButtonOptions(
      iconTheme: QuillIconTheme(
        iconButtonUnselectedData: IconButtonData(
          color: cs.onSurface,
          style: quill_material.IconButton.styleFrom(
            enabledMouseCursor: SystemMouseCursors.click,
            disabledMouseCursor: SystemMouseCursors.basic,
            backgroundColor: cs.onSurface.withValues(alpha: 0.05),
            shape: quill_material.RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        ),
        iconButtonSelectedData: IconButtonData(
          style: quill_material.IconButton.styleFrom(
            enabledMouseCursor: SystemMouseCursors.click,
            disabledMouseCursor: SystemMouseCursors.basic,
            foregroundColor: cs.onPrimary,
            backgroundColor: cs.primary,
            shape: quill_material.RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        ),
      ),
    );

    // flutter_quill hardcodes increase indent before decrease, and
    // `showIndent` is one switch for both. Its two slots stay where they are,
    // beside the list and quote buttons, and each draws the other's button:
    // decrease first, then increase, the order every other document editor
    // uses (#2463).
    QuillToolbarIndentButtonOptions indentSlot({required bool isIncrease}) =>
        QuillToolbarIndentButtonOptions(
          // Untyped on purpose: flutter_quill's resolver calls this through
          // `(dynamic, dynamic) => Widget`, which a typed closure is not.
          childBuilder: (dynamic _, dynamic _) => QuillToolbarIndentButton(
            key: ValueKey(
              isIncrease
                  ? 'document_editor_indent_increase'
                  : 'document_editor_indent_decrease',
            ),
            controller: controller,
            isIncrease: isIncrease,
            baseOptions: baseOptions,
          ),
        );

    // flutter_quill wraps its on/off buttons in a Tooltip, which leaves the
    // button itself without a name for a screen reader. The same button with
    // the tooltip as its own has one (#5741). Untyped for the same reason as
    // the indent slots; `state` carries what the button shows and runs.
    Widget Function(dynamic, dynamic) toggle(String label, IconData icon) =>
        (dynamic _, dynamic state) => QuillToolbarIconButton(
          tooltip: label,
          icon: Icon(icon, size: kDefaultIconSize * kDefaultIconButtonFactor),
          isSelected: state.isToggled as bool,
          onPressed: state.onPressed as VoidCallback?,
          iconTheme: baseOptions.iconTheme,
        );
    QuillToolbarToggleStyleButtonOptions style(String label, IconData icon) =>
        QuillToolbarToggleStyleButtonOptions(childBuilder: toggle(label, icon));

    return Theme(
      data: toolbarTheme,
      child: Container(
        decoration: BoxDecoration(
          color: cs.surfaceContainer,
          border: Border(bottom: BorderSide(color: cs.outline)),
        ),
        // Centered while every button fits. Quill lays its buttons out in a
        // `Wrap`, which the scroller's unbounded width holds to one line.
        alignment: Alignment.center,
        child: QuarkToolbarScroller(
          child: quill_material.MenuButtonTheme(
            // The heading menu's rows, which take their theme from
            // package:flutter/material rather than from Quark's.
            data: quill_material.MenuButtonThemeData(
              style: quill_material.MenuItemButton.styleFrom(
                enabledMouseCursor: SystemMouseCursors.click,
                disabledMouseCursor: SystemMouseCursors.basic,
              ),
            ),
            child: QuillSimpleToolbar(
              controller: controller,
              config: QuillSimpleToolbarConfig(
                toolbarIconAlignment: WrapAlignment.center,
                buttonOptions: QuillSimpleToolbarButtonOptions(
                  base: baseOptions,
                  bold: style('Bold', QuarkIcons.format_bold),
                  italic: style('Italic', QuarkIcons.format_italic),
                  underLine: style('Underline', QuarkIcons.format_underlined),
                  strikeThrough: style(
                    'Strike through',
                    QuarkIcons.format_strikethrough,
                  ),
                  inlineCode: style('Inline code', QuarkIcons.code),
                  listNumbers: style(
                    'Numbered list',
                    QuarkIcons.format_list_numbered,
                  ),
                  listBullets: style(
                    'Bullet list',
                    QuarkIcons.format_list_bulleted,
                  ),
                  toggleCheckList: QuillToolbarToggleCheckListButtonOptions(
                    childBuilder: toggle('Checked list', QuarkIcons.check_box),
                  ),
                  codeBlock: style('Code block', QuarkIcons.code),
                  quote: style('Quote', QuarkIcons.format_quote),
                  indentIncrease: indentSlot(isIncrease: false),
                  indentDecrease: indentSlot(isIncrease: true),
                  selectHeaderStyleDropdownButton:
                      QuillToolbarSelectHeaderStyleDropdownButtonOptions(
                        textStyle: TextStyle(color: cs.onSurface, fontSize: 13),
                      ),
                  backgroundColor: QuillToolbarColorButtonOptions(
                    customOnPressedCallback: onPickBackgroundColor,
                  ),
                ),
                showFontFamily: false,
                showFontSize: false,
                showInlineCode: true,
                showCodeBlock: true,
                showQuote: true,
                showLink: false,
                showSearchButton: false,
                showSubscript: false,
                showSuperscript: false,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
