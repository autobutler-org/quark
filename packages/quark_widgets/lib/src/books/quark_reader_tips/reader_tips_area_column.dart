import 'package:material_ui/material_ui.dart';

import '../../models/reader_tip_area.dart';
import '../../theme/quark_tokens.dart';

/// One tap or navigation zone rendered inside `QuarkReaderTips` (#4916): an
/// optional icon badge over a centered plain-words label that wraps cleanly on
/// narrow screens.
class ReaderTipsAreaColumn extends StatelessWidget {
  /// Creates a column describing [area].
  const ReaderTipsAreaColumn({required this.area, super.key});

  /// The area's label, icon, and identifier.
  final ReaderTipArea area;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final icon = area.icon;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingSm,
        vertical: tokens.spacingMd,
      ),
      // Scrolls when large text makes a narrow zone taller than the page.
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: tokens.spacingSm,
            children: [
              if (icon != null)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.card,
                    border: Border.all(color: tokens.outline),
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(tokens.spacingSm),
                    child: Icon(icon, size: 22, color: tokens.cardForeground),
                  ),
                ),
              Text(
                area.label,
                textAlign: TextAlign.center,
                softWrap: true,
                style: textTheme.bodyMedium?.copyWith(
                  color: tokens.foreground,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
