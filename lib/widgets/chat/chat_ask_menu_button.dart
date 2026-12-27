import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The button beside the composer in a channel where an event can be planned
/// as well as a poll posted (#5639): a menu of the two. Elsewhere the page
/// shows the poll button alone.
///
/// Keys: `chat_ask` on the button, `chat_new_poll` and `chat_plan_event` on
/// its rows.
class ChatAskMenuButton extends StatelessWidget {
  /// Creates the button.
  const ChatAskMenuButton({
    required this.onPoll,
    required this.onEvent,
    super.key,
  });

  /// Opens the poll form.
  final VoidCallback onPoll;

  /// Opens the event form.
  final VoidCallback onEvent;

  @override
  Widget build(BuildContext context) => QuarkBarMenuButton(
    buttonKey: const ValueKey('chat_ask'),
    icon: QuarkIcons.poll,
    tooltip: 'New poll or event',
    menuChildren: [
      MenuItemButton(
        key: const ValueKey('chat_new_poll'),
        onPressed: onPoll,
        child: quarkMenuLabel(
          leading: const Icon(QuarkIcons.poll),
          label: const Text('Poll'),
        ),
      ),
      MenuItemButton(
        key: const ValueKey('chat_plan_event'),
        onPressed: onEvent,
        child: quarkMenuLabel(
          leading: const Icon(QuarkIcons.calendar_today_outlined),
          label: const Text('Event'),
        ),
      ),
    ],
  );
}
