import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// An icon beside a short label inside a `QuarkReaderLayoutSection` choice
/// button; wraps the label under the icon when large system text leaves no
/// room beside it.
class ReaderLayoutLabeledIcon extends StatelessWidget {
  /// Creates a visual [icon] paired with [label].
  const ReaderLayoutLabeledIcon({
    required this.icon,
    required this.label,
    super.key,
  });

  /// The visual icon representing the option.
  final Widget icon;

  /// The short word naming the option.
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: tokens.spacingSm,
      runSpacing: tokens.spacingXs,
      children: [
        icon,
        Text(label, textAlign: TextAlign.center),
      ],
    );
  }
}
