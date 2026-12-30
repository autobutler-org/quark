import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../../theme/quark_tokens.dart';

/// The small line a message that says someone is in voice (#5944) is drawn as:
/// its [text], the [time] it was sent, and [button], which wraps under them
/// where they don't fit side by side.
///
/// A part of `ChatMessageRow`, tested through `QuarkMessageList`.
class ChatInVoiceLine extends StatelessWidget {
  /// Creates the line.
  const ChatInVoiceLine({
    required this.text,
    this.time,
    this.button,
    super.key,
  });

  /// Who is in voice, as a sentence.
  final String text;

  /// When it was sent, or null when the row's header already says.
  final String? time;

  /// Joins the voice room; null draws none.
  final Widget? button;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Wrap(
      spacing: tokens.spacingSm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              QuarkIcons.headphones,
              size: 16,
              color: tokens.secondaryForeground,
            ),
            SizedBox(width: tokens.spacingSm),
            Flexible(
              child: Text(
                text,
                style: TextStyle(
                  color: tokens.secondaryForeground,
                  fontSize: 13,
                ),
              ),
            ),
            if (time case final time?) ...[
              SizedBox(width: tokens.spacingSm),
              Text(
                time,
                style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
              ),
            ],
          ],
        ),
        ?button,
      ],
    );
  }
}
