import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Holds a draft so the event form can be edited in the gallery, the way a
/// page's controller holds it in the app, flags an end before the start, and
/// keeps Save off until the draft has a title and ends after it starts.
class CalendarEventEditorDemo extends StatefulWidget {
  /// Creates the demo, logging each change and action to [log].
  const CalendarEventEditorDemo({
    required this.initial,
    required this.log,
    this.isNew = false,
    super.key,
  });

  /// The draft the form opens with.
  final CalendarEventDraft initial;

  /// The gallery's event log.
  final void Function(String event) log;

  /// Whether the form creates an event rather than editing one.
  final bool isNew;

  @override
  State<CalendarEventEditorDemo> createState() =>
      _CalendarEventEditorDemoState();
}

class _CalendarEventEditorDemoState extends State<CalendarEventEditorDemo> {
  late CalendarEventDraft _draft = widget.initial;

  @override
  Widget build(BuildContext context) {
    return CalendarEventEditor(
      draft: _draft,
      isNew: widget.isNew,
      people: const ['maya', 'sam', 'robin'],
      me: 'maya',
      timeError: _draft.endsAfterStart
          ? null
          : 'The event has to end after it starts.',
      repeatError: _draft.repeatEndsInTime
          ? null
          : "The repeat can't end before the event starts.",
      yearError: switch (_draft.yearIssue) {
        CalendarYearIssue.invalid =>
          'Enter a four-digit year, or leave it blank.',
        CalendarYearIssue.notLeapYear => 'February 29 is only in leap years.',
        null => null,
      },
      onChanged: (draft) {
        widget.log(
          'onChanged ${draft.savedTitle} ${draft.savedStart}–${draft.savedEnd}'
          ' repeat ${CalendarLabels.repeatSummary(draft.repeat, draft.start, interval: draft.repeatInterval, weekdays: draft.repeatWeekdays, monthlyBy: draft.repeatMonthlyBy, until: draft.savedRepeatUntil)}'
          ' for ${draft.household ? 'everyone' : draft.people}'
          '${draft.isPrivate ? ' (private)' : ''}',
        );
        setState(() => _draft = draft);
      },
      onSave:
          _draft.hasUnknownRepeat ||
              _draft.title.trim().isEmpty ||
              !_draft.hasValidYear ||
              !_draft.endsAfterStart ||
              !_draft.repeatEndsInTime
          ? null
          : () => widget.log('onSave'),
      onCancel: () => widget.log('onCancel'),
      onDelete: widget.isNew ? null : () => widget.log('onDelete'),
    );
  }
}
