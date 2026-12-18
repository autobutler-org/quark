import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/deleted_calendar_events_controller.dart';
import 'package:quark/widgets/calendar/calendar_deleted_events_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens Recently deleted over the calendar (#4828): a bottom sheet on a phone
/// and a dialog on a wider screen, loading soft-deleted events through
/// [calendar] and refreshing [calendar] whenever one is restored.
Future<void> showCalendarDeletedEvents(
  BuildContext context, {
  required CalendarController calendar,
}) async {
  final controller = DeletedCalendarEventsController.of(calendar);
  unawaited(controller.load());
  final compact =
      MediaQuery.sizeOf(context).width < QuarkBarChip.compactBreakpoint;
  Widget content() =>
      CalendarDeletedEventsDialog(controller: controller, now: calendar.now);
  try {
    if (compact) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) =>
            FractionallySizedBox(heightFactor: 0.85, child: content()),
      );
    } else {
      await showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520, maxHeight: 640),
            child: content(),
          ),
        ),
      );
    }
  } finally {
    controller.dispose();
  }
}
