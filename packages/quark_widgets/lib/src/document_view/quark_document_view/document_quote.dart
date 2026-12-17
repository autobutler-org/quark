import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// A block inside one or more block quotes: indented behind a rule for each
/// level.
class DocumentQuote extends StatelessWidget {
  /// Creates a quote of [depth] levels around [child].
  const DocumentQuote({
    required this.depth,
    required this.color,
    required this.child,
    super.key,
  });

  /// The number of quotes the block sits inside; capped at 4 when drawn so a
  /// deep quote still leaves room for its text.
  final int depth;

  /// The color of the rules.
  final Color color;

  /// The quoted block.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    var quoted = child;
    for (var level = 0; level < depth.clamp(1, 4); level++) {
      quoted = DecoratedBox(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: color, width: 3)),
        ),
        child: Padding(
          padding: EdgeInsets.only(left: tokens.spacingMd),
          child: quoted,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(left: tokens.spacingSm),
      child: quoted,
    );
  }
}
