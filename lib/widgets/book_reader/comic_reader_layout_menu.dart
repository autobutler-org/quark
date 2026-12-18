import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// App-bar button that opens a menu to switch the comic viewer's
/// [ComicLayoutMode] (#4909).
///
/// Keys: `comic_layout_menu` on the button and `comic_layout_<mode>` on each
/// entry.
class ComicReaderLayoutMenu extends StatelessWidget {
  /// Currently selected layout mode.
  final ComicLayoutMode selected;

  /// Called when the user picks a layout mode.
  final ValueChanged<ComicLayoutMode> onSelected;

  const ComicReaderLayoutMenu({
    required this.selected,
    required this.onSelected,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (buttonContext) => QuarkBarIconButton(
        key: const ValueKey('comic_layout_menu'),
        icon: QuarkIcons.view_column_outlined,
        tooltip: 'Page layout',
        onPressed: () => showQuarkMenu(
          buttonContext,
          position: quarkMenuAnchor(buttonContext),
          entries: [
            for (final mode in ComicLayoutMode.values)
              QuarkMenuEntry(
                key: ValueKey('comic_layout_${mode.name}'),
                label: mode.label,
                icon: mode == selected ? QuarkIcons.check : null,
                onSelected: () => onSelected(mode),
              ),
          ],
        ),
      ),
    );
  }
}
