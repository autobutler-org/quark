import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/calendar_links.dart';
import 'package:quark/widgets/calendar/calendar_event_details_host.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Follow-up action chosen from the calendar event details view (#4823).
enum CalendarEventDetailsAction {
  /// Open the event form to edit this event.
  edit,

  /// Open the event form pre-filled as a new event with the same fields.
  copy,

  /// The event was deleted from the details view (#4828).
  deleted,
}

/// Opens an event to read before editing (#4823): a bottom sheet on a phone
/// and a dialog on a wider screen, like `showCalendarEventEditor`.
///
/// Tapping the place, a link, or a phone number launches it externally via
/// `url_launcher`. For a past occurrence, photos taken during it load once the
/// view is open (#4830). Returns [CalendarEventDetailsAction.edit] or
/// [CalendarEventDetailsAction.copy] when either button is pressed, or null
/// when closed or deleted.
Future<CalendarEventDetailsAction?> showCalendarEventDetails(
  BuildContext context, {
  required CalendarController calendar,
  required CalendarEvent event,
  required CalendarEventItem occurrence,
  TakenSpanController Function(DateTime from, DateTime to) photosBetween =
      _photosBetween,
  Future<bool> Function(Uri uri)? launchExternal,
}) async {
  final launch = launchExternal ?? _launchExternal;
  final span = photosBetween(occurrence.start, occurrence.end);
  final TakenSpanController? photos;
  if (span.hasStarted) {
    photos = span;
    unawaited(photos.load());
  } else {
    photos = null;
    span.dispose();
  }

  Future<void> openPlace(String place) async {
    final primary = calendarPlaceUri(place);
    final opened = await launch(primary);
    if (!opened && primary.scheme == 'geo') {
      await launch(calendarPlaceFallbackUri(place));
    }
  }

  var deleted = false;
  Widget host(BuildContext ctx) => CalendarEventDetailsHost(
    event: event,
    occurrence: occurrence,
    today: calendar.today,
    delete: (id) async {
      await calendar.delete(id);
      deleted = true;
    },
    deleteOccurrence: calendar.deleteOccurrence,
    people: calendar.household,
    showPeople: calendar.hasHousehold,
    photos: photos,
    ownsPhotos: true,
    onSeeAllPhotos: () {
      Navigator.of(ctx).pop();
      context.push(
        AppRoutes.photosTakenBetween(
          occurrence.start,
          occurrence.end,
          title: occurrence.title,
        ),
      );
    },
    onEdit: () => Navigator.of(ctx).pop(CalendarEventDetailsAction.edit),
    onCopy: () => Navigator.of(ctx).pop(CalendarEventDetailsAction.copy),
    onClose: () => Navigator.of(ctx).pop(),
    onOpenPlace: (place) => unawaited(openPlace(place)),
    onOpenLink: (uri) => unawaited(launch(uri)),
    onCallPhone: (phone) => unawaited(launch(calendarPhoneUri(phone))),
  );

  final compact =
      MediaQuery.sizeOf(context).width < QuarkBarChip.compactBreakpoint;
  final action = compact
      ? await showModalBottomSheet<CalendarEventDetailsAction>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          builder: (ctx) => ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.9,
            ),
            child: host(ctx),
          ),
        )
      : await showDialog<CalendarEventDetailsAction>(
          context: context,
          builder: (ctx) => Dialog(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520, maxHeight: 760),
              child: host(ctx),
            ),
          ),
        );
  return deleted ? CalendarEventDetailsAction.deleted : action;
}

Future<bool> _launchExternal(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

TakenSpanController _photosBetween(DateTime from, DateTime to) =>
    TakenSpanController(
      from: from,
      to: to,
      pageSize: CalendarEventPhotoStrip.maxPhotos,
    );
