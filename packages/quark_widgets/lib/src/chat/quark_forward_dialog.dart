import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/chat_channel_item.dart';
import '../theme/quark_tokens.dart';

/// Asks where to forward a message (#4638): the channels and direct messages
/// the caller says the account can write in, one tap each. The copy says
/// "Forwarded" and nothing of where it came from, and the dialog says so.
///
/// It does not close itself, and it decides nothing. Which places are
/// listed, which of them can't take the copy right now and why, sending,
/// and errors are the caller's: [destinations] and [unavailable] in,
/// [onSelected] out. While [sendingId] is set its row shows a loader and
/// every row and the cancel button are disabled. [error] says why the last
/// forward failed.
///
/// A channel is drawn as `#name` with a lock when private; a direct message
/// by its people.
///
/// Key prefixes: `forward_destination_<id>` on each row, `forward_cancel` on
/// the cancel button, and `forward_empty` on the line shown when there is
/// nowhere to forward to.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => QuarkForwardDialog(
///     destinations: controller.forwardDestinations(messageId),
///     sendingId: sending,
///     onSelected: (item) => forward(messageId, item.id),
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class QuarkForwardDialog extends StatelessWidget {
  /// Creates the dialog over [destinations].
  const QuarkForwardDialog({
    required this.destinations,
    required this.onSelected,
    required this.onCancel,
    this.unavailable = const {},
    this.sendingId,
    this.error,
    super.key,
  });

  /// Where the copy can go, in the order shown: named channels and direct
  /// messages alike, told apart by [ChatChannelItem.isDirect].
  final List<ChatChannelItem> destinations;

  /// Called with the place tapped; the caller sends the copy there.
  final ValueChanged<ChatChannelItem> onSelected;

  /// Called when the cancel button is tapped.
  final VoidCallback onCancel;

  /// Places listed but not open to a copy now, by id, each with the sentence
  /// saying why, such as a slow mode's wait. Their rows are disabled.
  final Map<String, String> unavailable;

  /// The place the copy is going to, while it goes.
  final String? sendingId;

  /// A sentence saying why the last forward failed, composed by the caller.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final sending = sendingId != null;
    return AlertDialog(
      scrollable: true,
      title: const Text('Forward to'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'The copy is from you and says "Forwarded". It does not say who '
              'wrote it or where.',
              style: TextStyle(color: tokens.mutedForeground),
            ),
            SizedBox(height: tokens.spacingSm),
            if (destinations.isEmpty)
              Text(
                'There is nowhere you can send a copy of this message.',
                key: const ValueKey('forward_empty'),
                style: TextStyle(color: tokens.mutedForeground),
              ),
            for (final item in destinations)
              ListTile(
                key: ValueKey('forward_destination_${item.id}'),
                contentPadding: EdgeInsets.zero,
                enabled: !sending && !unavailable.containsKey(item.id),
                leading: Icon(
                  item.isDirect
                      ? QuarkIcons.person_outline
                      : item.isPrivate
                      ? QuarkIcons.lock_outline
                      : QuarkIcons.tag,
                  size: 20,
                ),
                title: Text(
                  item.isDirect ? item.name : '#${item.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: switch (unavailable[item.id]) {
                  final why? => Text(why),
                  null => null,
                },
                trailing: sendingId == item.id
                    ? const QuarkLoader(size: 20)
                    : null,
                onTap: () => onSelected(item),
              ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(error, style: TextStyle(color: tokens.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('forward_cancel'),
          onPressed: sending ? null : onCancel,
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
