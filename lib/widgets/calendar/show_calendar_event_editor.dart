import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/widgets/calendar/ask_for_calendar_alerts.dart';
import 'package:quark/widgets/calendar/calendar_event_editor_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the event form over the calendar: a bottom sheet on a phone, a
/// dialog on a wider screen (#2490). It opens on [draft], editing event
/// [eventId] or creating one when that is null, and saves and deletes through
/// [calendar]. It completes when the form closes.
///
/// Opened from [occurrence], an event that has started also shows the photos
/// taken during that occurrence (#4830), asked for once the form is open; See
/// all closes the form and opens them in Photos. An event still to come never
/// asks.
///
/// Once a save with a reminder closes the form, a phone that never asked
/// whether it may alert asks now (#4845), through [alerts]. Returns true when
/// the event was deleted so the page can offer Undo (#4828).
Future<bool> showCalendarEventEditor(
  BuildContext context, {
  required CalendarController calendar,
  required CalendarEventDraft draft,
  int? eventId,
  bool isOwner = true,
  bool hasOwner = true,
  CalendarEventItem? occurrence,
  TakenSpanController Function(DateTime from, DateTime to) photosBetween =
      _photosBetween,
  CalendarAlertsController? alerts,
}) async {
  final phoneAlerts = alerts ?? CalendarAlertsController.instance;
  var savedReminder = false;
  var deleted = false;
  final editor = CalendarEditorController(
    draft: draft,
    eventId: eventId,
    isOwner: isOwner,
    hasOwner: hasOwner,
    me: calendar.currentUsername(),
    save: (draft, {id, scope}) async {
      if (scope != null && occurrence != null) {
        await calendar.saveOccurrence(occurrence, draft, scope);
      } else {
        await calendar.save(draft, id: id);
      }
      savedReminder = draft.reminderMinutes != null;
    },
    delete: (id, {scope}) async {
      if (scope != null && occurrence != null) {
        await calendar.deleteOccurrence(occurrence, scope);
      } else {
        await calendar.delete(id);
        deleted = true;
      }
    },
  );
  final span = occurrence == null
      ? null
      : photosBetween(occurrence.start, occurrence.end);
  final photos = span != null && span.hasStarted ? span : null;
  unawaited(photos?.load());
  Widget host(BuildContext ctx) => CalendarEventEditorHost(
    editor: editor,
    photos: photos,
    alerts: phoneAlerts,
    people: calendar.household,
    me: calendar.currentUsername(),
    onSeeAllPhotos: occurrence == null
        ? null
        : () {
            Navigator.of(ctx).pop();
            context.push(
              AppRoutes.photosTakenBetween(
                occurrence.start,
                occurrence.end,
                title: occurrence.title,
              ),
            );
          },
  );
  final compact =
      MediaQuery.sizeOf(context).width < QuarkBarChip.compactBreakpoint;
  try {
    if (compact) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (ctx) => Padding(
          // The keyboard pushes the form up rather than covering Save.
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: FractionallySizedBox(heightFactor: 0.92, child: host(ctx)),
        ),
      );
    } else {
      await showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520, maxHeight: 760),
            child: host(ctx),
          ),
        ),
      );
    }
  } finally {
    editor.dispose();
    span?.dispose();
  }
  if (savedReminder && context.mounted) {
    await askForCalendarAlerts(context, phoneAlerts);
  }
  return deleted;
}

TakenSpanController _photosBetween(DateTime from, DateTime to) =>
    TakenSpanController(
      from: from,
      to: to,
      pageSize: CalendarEventPhotoStrip.maxPhotos,
    );
