import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// The line under a channel's header that says why its voice room can't be
/// joined from here (#5940), in place of the `QuarkRoomButton`.
///
/// It wraps rather than cut the sentence short, so a phone shows all of it.
///
/// Key prefix: `room_notice` on the line.
///
/// ```dart
/// QuarkRoomNotice(message: Errors.voiceRoomNeedsApp);
/// ```
class QuarkRoomNotice extends StatelessWidget {
  /// Creates the line reading [message].
  const QuarkRoomNotice({required this.message, super.key});

  /// Why the room can't be joined and what to do instead, as sentences from
  /// the app.
  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      key: const ValueKey('room_notice'),
      padding: EdgeInsets.only(top: tokens.spacingXs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(QuarkIcons.headset_off, size: 16, color: tokens.mutedForeground),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
