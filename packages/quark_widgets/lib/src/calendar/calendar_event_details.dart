import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/calendar_event_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_event_chip.dart';
import 'calendar_event_details/event_details_actions.dart';
import 'calendar_event_details/event_details_line.dart';
import 'calendar_event_details/event_details_notes.dart';
import 'calendar_event_editor/event_private_notice.dart';
import 'calendar_event_details/event_details_place.dart';
import 'calendar_event_people.dart';
import 'calendar_labels.dart';

/// The read-first view of a calendar event (#4823): its title in large type
/// with its color, when it takes place in plain words, who it is for, how it
/// repeats, its reminder, its place, its notes, and who added it, with Edit,
/// Copy, Delete and Close actions.
///
/// The caller places it in a bottom sheet on a phone or a dialog on a wider
/// screen. It never launches a URL, a phone dialer, or a maps app itself:
/// tapping the place calls [onOpenPlace], and tapping a link or phone number
/// in [notes] calls [onOpenLink] or [onCallPhone]. A saved past event's caller
/// may pass [photos], shown under the header (such as a
/// `CalendarEventPhotoStrip`).
///
/// Key prefixes: `event_details_edit`, `event_details_copy`,
/// `event_details_delete`, `event_details_place` and `event_details_close`.
///
/// ```dart
/// CalendarEventDetails(
///   event: item,
///   today: today,
///   notes: 'Call 555-0199 or see https://example.com',
///   owner: 'ada',
///   onEdit: () => openEditor(item),
///   onCopy: () => copyEvent(item),
///   onDelete: () => confirmDelete(item),
///   onClose: () => Navigator.of(context).pop(),
///   onOpenPlace: openInMaps,
///   onOpenLink: openInBrowser,
///   onCallPhone: dialNumber,
/// );
/// ```
class CalendarEventDetails extends StatelessWidget {
  /// Creates the read-first view for [event].
  const CalendarEventDetails({
    required this.event,
    required this.today,
    required this.onClose,
    this.notes = '',
    this.owner = '',
    this.showPeople = true,
    this.avatarBuilder,
    this.photos,
    this.isBusy = false,
    this.error,
    this.onEdit,
    this.onCopy,
    this.onDelete,
    this.onOpenPlace,
    this.onOpenLink,
    this.onCallPhone,
    super.key,
  });

  /// The occurrence that was opened.
  final CalendarEventItem event;

  /// Today's date, used to word relative dates such as "Today" and "Tomorrow".
  final DateTime today;

  /// The event's notes; blank leaves the row out.
  final String notes;

  /// The username of the account that added the event; blank leaves it out.
  final String owner;

  /// Whether to show who the event is for. Pass false when the household has
  /// only one account.
  final bool showPeople;

  /// Builds a person's picture at a diameter for the people row; null draws
  /// initials.
  final Widget Function(BuildContext context, String name, double size)?
  avatarBuilder;

  /// Optional widget shown under the header, such as `CalendarEventPhotoStrip`
  /// for a past event.
  final Widget? photos;

  /// Whether an action (such as delete) is in flight, disabling buttons.
  final bool isBusy;

  /// Caller-composed sentence about a failed action, or null.
  final String? error;

  /// Called when Edit is pressed; null hides the Edit button.
  final VoidCallback? onEdit;

  /// Called when Copy is pressed; null hides the Copy button.
  final VoidCallback? onCopy;

  /// Called when Delete is pressed; null hides the Delete button.
  final VoidCallback? onDelete;

  /// Called when Close is pressed.
  final VoidCallback onClose;

  /// Called with the event's place when tapped; null draws it as plain text.
  final ValueChanged<String>? onOpenPlace;

  /// Called with a web link's [Uri] when tapped in [notes]; null leaves links
  /// unstyled.
  final ValueChanged<Uri>? onOpenLink;

  /// Called with a normalized phone number when tapped in [notes]; null leaves
  /// phone numbers unstyled.
  final ValueChanged<String>? onCallPhone;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final title = event.title.trim().isEmpty ? '(No title)' : event.title;
    final when = CalendarLabels.eventWhen(
      event.start,
      event.end,
      allDay: event.allDay,
      today: today,
      use24Hour: use24Hour,
    );
    final repeat = CalendarLabels.repeatSentence(
      event.repeat,
      event.start,
      interval: event.repeatInterval,
      weekdays: event.repeatWeekdays,
      monthlyBy: event.repeatMonthlyBy,
      until: event.repeatUntil,
    );
    final reminder = event.reminderMinutes == null
        ? ''
        : CalendarLabels.reminder(
            event.reminderMinutes!,
            allDay: event.allDay,
            use24Hour: use24Hour,
          );
    final place = event.location.trim();
    final trimmedNotes = notes.trim();
    final trimmedOwner = owner.trim();
    final forWhom = showPeople
        ? CalendarLabels.forPeople(event.people, household: event.household)
        : '';

    final bodyStyle = TextStyle(
      fontSize: 16,
      height: 1.4,
      color: tokens.foreground,
    );
    final whenStyle = bodyStyle.copyWith(fontWeight: FontWeight.w500);
    final ownerStyle = TextStyle(
      fontSize: 14,
      height: 1.4,
      color: tokens.secondaryForeground,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacingLg,
            tokens.spacingLg,
            tokens.spacingLg,
            tokens.spacingSm,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 7),
                child: ExcludeSemantics(
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: eventColor(tokens, event.colorIndex),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
              SizedBox(width: tokens.spacingMd),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                      color: tokens.foreground,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              tokens.spacingLg,
              tokens.spacingSm,
              tokens.spacingLg,
              tokens.spacingLg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacingMd,
              children: [
                if (event.isPrivate) const EventPrivateNotice(),
                EventDetailsLine(
                  icon: event.allDay
                      ? QuarkIcons.calendar_month_outlined
                      : QuarkIcons.schedule_rounded,
                  child: Text(when, style: whenStyle),
                ),
                ?photos,
                if (forWhom.isNotEmpty)
                  EventDetailsLine(
                    icon: QuarkIcons.group_outlined,
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: tokens.spacingSm,
                      runSpacing: tokens.spacingXs,
                      children: [
                        if (event.people.isNotEmpty)
                          CalendarEventPeople(
                            people: event.people,
                            size: 24,
                            avatarBuilder: avatarBuilder,
                          ),
                        Text(forWhom, style: bodyStyle),
                      ],
                    ),
                  ),
                if (repeat.isNotEmpty)
                  EventDetailsLine(
                    icon: QuarkIcons.event_repeat_outlined,
                    child: Text(repeat, style: bodyStyle),
                  ),
                if (reminder.isNotEmpty)
                  EventDetailsLine(
                    icon: QuarkIcons.notifications_outlined,
                    child: Text(reminder, style: bodyStyle),
                  ),
                if (place.isNotEmpty)
                  EventDetailsPlace(
                    place: place,
                    style: bodyStyle,
                    onOpenPlace: onOpenPlace,
                  ),
                if (trimmedNotes.isNotEmpty)
                  EventDetailsLine(
                    icon: QuarkIcons.notes_rounded,
                    child: EventDetailsNotes(
                      text: trimmedNotes,
                      style: bodyStyle,
                      onOpenLink: onOpenLink,
                      onCallPhone: onCallPhone,
                    ),
                  ),
                if (trimmedOwner.isNotEmpty)
                  EventDetailsLine(
                    icon: QuarkIcons.person_outline,
                    child: Text('Added by $trimmedOwner', style: ownerStyle),
                  ),
              ],
            ),
          ),
        ),
        EventDetailsActions(
          onEdit: onEdit,
          onCopy: onCopy,
          onDelete: onDelete,
          onClose: onClose,
          isBusy: isBusy,
          error: error,
        ),
      ],
    );
  }
}
