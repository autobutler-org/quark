import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// A section heading in the play queue list, with an optional [action] at its
/// end, such as the clear-queue button.
class MusicQueueHeading extends StatelessWidget {
  /// Creates a heading reading [text].
  const MusicQueueHeading({required this.text, this.action, super.key});

  /// The heading's words.
  final String text;

  /// A button at the heading's end. Null leaves the heading alone.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingMd,
        tokens.spacingSm,
        tokens.spacingXs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.titleSmall),
          ),
          ?action,
        ],
      ),
    );
  }
}
