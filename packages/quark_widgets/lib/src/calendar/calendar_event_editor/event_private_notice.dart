import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// A concise notice at the top of an opened private event saying "Only you can
/// see this" beside a lock icon (#4840).
///
/// Key prefixes: `event_private_notice`.
class EventPrivateNotice extends StatelessWidget {
  /// Creates the private-event notice.
  const EventPrivateNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      key: const ValueKey('event_private_notice'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.input,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        spacing: 8,
        children: [
          Icon(
            QuarkIcons.lock_outline,
            size: 16,
            color: tokens.secondaryForeground,
          ),
          Expanded(
            child: Text(
              'Only you can see this',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: tokens.secondaryForeground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
