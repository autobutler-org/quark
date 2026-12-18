import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import 'reader_tips_divider_painter.dart';

/// A vertical dashed divider separating two areas inside `QuarkReaderTips`
/// (#4916), drawn in `QuarkTokens.outline`.
class ReaderTipsDivider extends StatelessWidget {
  /// Creates a dashed vertical divider filling the available height.
  const ReaderTipsDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ExcludeSemantics(
      child: SizedBox(
        width: 2,
        height: double.infinity,
        child: CustomPaint(
          painter: ReaderTipsDividerPainter(color: tokens.outline),
        ),
      ),
    );
  }
}
