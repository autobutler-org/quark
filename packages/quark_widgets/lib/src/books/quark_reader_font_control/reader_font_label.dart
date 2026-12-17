import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/book_font.dart';

/// What one of `QuarkReaderFontControl`'s buttons shows: [font]'s name drawn
/// in that font over its description in the app's type, and a check when it
/// is [chosen]. The button around it sets the colors.
class ReaderFontLabel extends StatelessWidget {
  /// Creates the label for [font].
  const ReaderFontLabel({required this.font, required this.chosen, super.key});

  /// The font named, and drawn in.
  final BookFont font;

  /// Whether [font] is the one chosen.
  final bool chosen;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              font.label,
              style: TextStyle(fontFamily: font.fontFamily, fontSize: 20),
            ),
            Text(
              font.description,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w400),
            ),
          ],
        ),
      ),
      if (chosen) const Icon(QuarkIcons.check),
    ],
  );
}
