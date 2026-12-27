import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../calendar/calendar_labels.dart';
import '../../models/chat_plan_item.dart';
import '../../theme/quark_tokens.dart';

/// The event a `QuarkPollCard` asks about: its title, when and where it is,
/// when it was first planned for if it has moved, and "Open in Calendar"
/// while [onOpen] is set and the event is still there.
///
/// Key prefixes: `poll_plan_title_<id>`, `poll_plan_when_<id>`,
/// `poll_plan_was_<id>`, `poll_plan_where_<id>` and `poll_plan_open_<id>`.
class PollPlanDetails extends StatelessWidget {
  /// Creates the details of [plan] for poll [id].
  const PollPlanDetails({
    required this.id,
    required this.plan,
    this.onOpen,
    super.key,
  });

  /// The poll message's id, which the keys carry.
  final String id;

  /// The event.
  final ChatPlanItem plan;

  /// Opens the event in the calendar. Null leaves the button out.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    String span(ChatPlanTime time) => CalendarLabels.eventSpan(
      time.start,
      time.end,
      allDay: time.allDay,
      use24Hour: use24Hour,
    );
    final movedFrom = plan.movedFrom;
    final rows = [
      (QuarkIcons.schedule_rounded, 'when', span(plan.time)),
      if (plan.location.isNotEmpty)
        (QuarkIcons.location_on_outlined, 'where', plan.location),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: tokens.spacingXs,
      children: [
        Text(
          plan.title,
          key: ValueKey('poll_plan_title_$id'),
          style: TextStyle(
            color: tokens.foreground,
            fontWeight: FontWeight.w600,
            fontSize: 16,
          ),
        ),
        for (final (icon, name, text) in rows)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingSm,
            children: [
              Icon(icon, size: 18, color: tokens.mutedForeground),
              Expanded(
                child: Text(
                  text,
                  key: ValueKey('poll_plan_${name}_$id'),
                  style: TextStyle(color: tokens.secondaryForeground),
                ),
              ),
            ],
          ),
        if (movedFrom != null)
          Text(
            'Was ${span(movedFrom)}',
            key: ValueKey('poll_plan_was_$id'),
            style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
          ),
        if (onOpen != null && !plan.isCanceled)
          TextButton.icon(
            key: ValueKey('poll_plan_open_$id'),
            onPressed: onOpen,
            icon: const Icon(QuarkIcons.calendar_today_outlined, size: 18),
            label: const Text('Open in Calendar'),
          ),
      ],
    );
  }
}
