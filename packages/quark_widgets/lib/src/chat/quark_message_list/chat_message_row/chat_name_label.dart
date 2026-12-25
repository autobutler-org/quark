import 'package:material_ui/material_ui.dart';

import '../../../theme/quark_tokens.dart';

/// The label someone chose for a chat (#5386), such as `Treasurer`: small and
/// muted in a thin outline, so it doesn't read as part of the name beside it
/// or as something the app says. A screen reader hears "Label: Treasurer".
///
/// A part of `ChatMessageRow` and `ChatMemberRow`, tested through them.
class ChatNameLabel extends StatelessWidget {
  /// Creates the label [text].
  const ChatNameLabel(this.text, {super.key});

  /// What they chose. Cut short with an ellipsis when it doesn't fit.
  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: tokens.outline),
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
        child: Text(
          text,
          semanticsLabel: 'Label: $text',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
        ),
      ),
    );
  }
}
