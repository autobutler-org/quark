import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// A break between scenes in a book: three spaced asterisks, centered.
class DocumentSceneBreak extends StatelessWidget {
  /// Creates a scene break drawn in [style].
  const DocumentSceneBreak({required this.style, super.key});

  /// The text style of the ornament, usually the body style in a muted color.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      child: Semantics(
        label: 'Scene break',
        excludeSemantics: true,
        child: Text('*   *   *', textAlign: TextAlign.center, style: style),
      ),
    );
  }
}
