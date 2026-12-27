import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/calendar_event_draft.dart';
import '../models/calendar_event_kind.dart';
import '../models/calendar_repeat.dart';
import '../theme/quark_tokens.dart';
import 'calendar_event_editor/editor_field_row.dart';
import 'calendar_event_editor/editor_picker_button.dart';
import 'calendar_event_editor/event_color_picker.dart';
import 'calendar_event_editor/event_kind_picker.dart';
import 'calendar_event_editor/event_private_notice.dart';
import 'calendar_event_editor/event_private_switch.dart';
import 'calendar_event_editor/event_who_picker.dart';
import 'calendar_event_editor/occasion_event_fields.dart';
import 'calendar_event_editor/reminder_picker.dart';
import 'calendar_phone_alerts.dart';
import 'calendar_event_editor/repeat_end_picker.dart';
import 'calendar_event_editor/repeat_preset_picker.dart';
import 'calendar_dates.dart';
import 'calendar_labels.dart';
import 'calendar_reminders.dart';

/// The one form for creating and editing a calendar event: title, who it is
/// for, all day, start and end, repeat and when it stops, reminder, color, location and
/// notes, with Save, Cancel and (for a saved event) Delete. For a new entry,
/// it also offers **Birthday** and **Anniversary** beside the ordinary event
/// (#4820), switching to a short form of whose name, date, "Year (optional)",
/// and reminder; editing a saved birthday or anniversary reopens that short
/// form. A saved event's
/// caller may hand in [photos], shown under the title: a
/// `CalendarEventPhotoStrip` of what was taken during it.
///
/// It edits nothing itself. Every change comes back through [onChanged] as a
/// new [CalendarEventDraft] and the caller hands the next draft in. The caller
/// validates, too: it passes a null [onSave] until the draft can be saved,
/// which disables Save, and [timeError], [repeatError] and [saveError] are
/// sentences it composed, shown under their fields. Date and time fields open the platform
/// pickers, an all-day reminder's time of day among them. It lays itself out for its width: labels beside fields in a
/// desktop dialog, above them in a phone's bottom sheet or wherever large
/// text leaves no room beside them. A long title wraps to two lines. It is only the form,
/// so the caller shows it in whichever of the two fits. Its body scrolls, so
/// give it a bounded height. The line under the reminder choices says
/// whether this device alerts, from [phoneAlerts].
///
/// The **Who** row (#4835) offers Everyone and each of [people], more than
/// one allowed, with pictures from [avatarBuilder] or initials without it. It
/// is left out when [people] holds one name or none: there is nobody to
/// choose between. While a reminder is set, a line under its choices says
/// who else it goes to, "Sam will be reminded." (#4857), when that is not
/// only [me].
///
/// The **Privacy** row (#4840) offers the "Only I can see this" switch when
/// creating an event or editing one the signed-in user owns ([isOwner]), and
/// disables it with a note for unowned events ([hasOwner] false) or events
/// naming other people. An opened private event shows "Only you can see this"
/// with a lock under the title.
///
/// With [isPlan] it is the form that plans an event from a chat channel
/// (#5639): titled "Plan an event", without the kind, **Privacy** and
/// **Repeat** rows, and saved by **Post**.
///
/// Key prefixes: `event_kind_event`, `event_kind_birthday`,
/// `event_kind_anniversary`, `event_occasion_name`, `event_occasion_month`,
/// `event_occasion_day`, `event_occasion_year`, `event_title`,
/// `event_private_notice`, `event_who_everyone`, `event_who_<username>`,
/// `event_who_private_note`, `event_private`, `event_private_note`,
/// `event_all_day`, `event_start_date`,
/// `event_start_time`, `event_end_date`, `event_end_time`,
/// `event_repeat_<preset>`, `event_repeat_custom`, `event_repeat_every_less`,
/// `event_repeat_every_value`, `event_repeat_every_more`,
/// `event_repeat_unit_<unit>`, `event_repeat_weekday_<mon..sun>`,
/// `event_repeat_monthly_<date|weekday|last_weekday>`,
/// `event_repeat_summary`, `event_repeat_unknown`,
/// `event_repeat_ends_never`, `event_repeat_ends_on`,
/// `event_repeat_until`, `event_remind_<minutes|off>`, `event_remind_time`,
/// `event_remind_who`, `event_remind_note`, `event_color_<index>`, `event_color_auto`,
/// `event_location`, `event_notes`, `event_save`, `event_cancel`,
/// `event_delete` and `event_close`.
///
/// ```dart
/// CalendarEventEditor(
///   draft: draft.value,
///   isNew: true,
///   onChanged: (next) => draft.value = next,
///   onSave: draft.value.title.trim().isEmpty ? null : save,
///   onCancel: () => Navigator.pop(context),
/// );
/// ```
class CalendarEventEditor extends StatefulWidget {
  /// Creates the form around [draft].
  const CalendarEventEditor({
    required this.draft,
    required this.onChanged,
    required this.onCancel,
    this.onSave,
    this.onDelete,
    this.isNew = true,
    this.isSaving = false,
    this.timeError,
    this.repeatError,
    this.yearError,
    this.saveError,
    this.photos,
    this.phoneAlerts = CalendarPhoneAlerts.elsewhere,
    this.people = const [],
    this.avatarBuilder,
    this.me,
    this.isOwner = true,
    this.hasOwner = true,
    this.isPlan = false,
    super.key,
  });

  /// The event as it stands.
  final CalendarEventDraft draft;

  /// Called with the draft after every change.
  final ValueChanged<CalendarEventDraft> onChanged;

  /// Called by Save. Null disables Save, as for a draft that is missing a
  /// title or ends before it starts.
  final VoidCallback? onSave;

  /// Called by Cancel and by the close button.
  final VoidCallback onCancel;

  /// Called by Delete. Null hides it, as for an event not yet saved.
  final VoidCallback? onDelete;

  /// Whether this creates an event: titles the form "New event" and focuses
  /// the title.
  final bool isNew;

  /// Whether a save is in flight: the buttons wait and Save shows a loader.
  final bool isSaving;

  /// The caller's sentence about the start and end, or null.
  final String? timeError;

  /// The caller's sentence about when the repeat stops, or null.
  final String? repeatError;

  /// The caller's sentence about the optional year on a birthday or
  /// anniversary, or null (#4820).
  final String? yearError;

  /// The caller's sentence about a failed save or delete, or null.
  final String? saveError;

  /// Shown under the title, or nothing when null: the photos taken during a
  /// saved event, which the caller loads after the form opens.
  final Widget? photos;

  /// Whether this device alerts when a reminder is due (#4845), which picks
  /// the line under the reminder choices.
  final CalendarPhoneAlerts phoneAlerts;

  /// The usernames the **Who** row offers, in order. Fewer than two hide it.
  final List<String> people;

  /// Builds a person's picture at a diameter for the **Who** row; null draws
  /// initials.
  final Widget Function(BuildContext context, String name, double size)?
  avatarBuilder;

  /// The username of the person editing, whom the reminder row does not
  /// name; null names everyone it reminds.
  final String? me;

  /// Whether the signed-in account owns this event (#4840). Only the owner
  /// (or the creator of a new event) may turn "Only I can see this" on or off.
  final bool isOwner;

  /// Whether this event has an owner (#4840). Events with no owner cannot be
  /// marked private.
  final bool hasOwner;

  /// Whether the event is being planned with other people (#5639): one event
  /// everyone can see, posted where they will answer. It leaves out the kind,
  /// Privacy and Repeat rows, and Save reads "Post".
  final bool isPlan;

  /// At this width and above, at the regular text size, the labels sit
  /// beside their fields. It grows with the text size.
  static const double wideWidth = 440;

  @override
  State<CalendarEventEditor> createState() => _CalendarEventEditorState();
}

class _CalendarEventEditorState extends State<CalendarEventEditor> {
  late final TextEditingController _title = TextEditingController(
    text: widget.draft.title,
  );
  late final TextEditingController _location = TextEditingController(
    text: widget.draft.location,
  );
  late final TextEditingController _notes = TextEditingController(
    text: widget.draft.notes,
  );
  late final TextEditingController _year = TextEditingController(
    text: widget.draft.occasionYear,
  );
  CalendarEventDraft? _lastOrdinaryDraft;
  bool _customRepeatOpen = false;

  @override
  void initState() {
    super.initState();
    if (!widget.draft.kind.isSpecial) {
      _lastOrdinaryDraft = widget.draft;
    }
  }

  @override
  void didUpdateWidget(CalendarEventEditor old) {
    super.didUpdateWidget(old);
    if (!widget.draft.kind.isSpecial) {
      _lastOrdinaryDraft = widget.draft;
    }
    // Follow a draft the caller replaced, without moving the cursor on the
    // echo of what was just typed.
    if (_title.text != widget.draft.title) _title.text = widget.draft.title;
    if (_location.text != widget.draft.location) {
      _location.text = widget.draft.location;
    }
    if (_notes.text != widget.draft.notes) _notes.text = widget.draft.notes;
    if (_year.text != widget.draft.occasionYear) {
      _year.text = widget.draft.occasionYear;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    _year.dispose();
    super.dispose();
  }

  void _selectKind(CalendarEventKind next) {
    final draft = widget.draft;
    if (next == draft.kind) return;
    if (!next.isSpecial) {
      final restored = _lastOrdinaryDraft;
      if (restored != null) {
        widget.onChanged(restored.copyWith(title: draft.title));
        return;
      }
      widget.onChanged(draft.withKind(next));
      return;
    }
    if (!draft.kind.isSpecial) {
      _lastOrdinaryDraft = draft;
    }
    widget.onChanged(draft.withKind(next));
  }

  String _heading(CalendarEventKind kind) => switch ((widget.isNew, kind)) {
    (true, CalendarEventKind.event) =>
      widget.isPlan ? 'Plan an event' : 'New event',
    (true, CalendarEventKind.birthday) => 'New birthday',
    (true, CalendarEventKind.anniversary) => 'New anniversary',
    (false, CalendarEventKind.event) => 'Edit event',
    (false, CalendarEventKind.birthday) => 'Edit birthday',
    (false, CalendarEventKind.anniversary) => 'Edit anniversary',
  };

  Future<void> _pickDate(DateTime initial, bool start) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(initial.year - 50),
      lastDate: DateTime(initial.year + 50),
    );
    if (picked == null || !mounted) return;
    final draft = widget.draft;
    widget.onChanged(
      start ? draft.withStartDate(picked) : draft.withEndDate(picked),
    );
  }

  Future<void> _pickRepeatUntil(DateTime initial) async {
    final first = widget.draft.start;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(first) ? first : initial,
      firstDate: CalendarDates.dateOnly(first),
      lastDate: DateTime(first.year + 50),
    );
    if (picked == null || !mounted) return;
    widget.onChanged(widget.draft.copyWith(repeatUntil: picked));
  }

  Future<void> _pickTime(DateTime initial, bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (picked == null || !mounted) return;
    final draft = widget.draft;
    widget.onChanged(
      start
          ? draft.withStartTime(picked.hour, picked.minute)
          : draft.withEndTime(picked.hour, picked.minute),
    );
  }

  /// Moves an all-day reminder of [minutes] to a picked time of day, on the
  /// date it already falls on.
  Future<void> _pickReminderTime(int minutes) async {
    final minuteOfDay = CalendarReminders.allDayMinuteOfDay(minutes);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minuteOfDay ~/ 60, minute: minuteOfDay % 60),
    );
    if (picked == null || !mounted) return;
    widget.onChanged(
      widget.draft.copyWith(
        reminderMinutes: CalendarReminders.allDayMinutes(
          daysBefore: CalendarReminders.allDayDaysBefore(minutes),
          minuteOfDay: picked.hour * 60 + picked.minute,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final draft = widget.draft;
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final busy = widget.isSaving;
    final saveAction = busy || draft.hasUnknownRepeat ? null : widget.onSave;
    final errorStyle = TextStyle(fontSize: 12, color: tokens.error);
    final namesOtherPeople = draft.namesOtherPeople(widget.me);
    final showPrivacy =
        !widget.isPlan && (widget.isNew || widget.isOwner || !widget.hasOwner);
    final saveLabel = Text(widget.isPlan ? 'Post' : 'Save');
    final canTogglePrivate = widget.isNew
        ? (draft.isPrivate || !namesOtherPeople)
        : (widget.hasOwner &&
              widget.isOwner &&
              (draft.isPrivate || !namesOtherPeople));
    final String? privateNote;
    if (!widget.isNew && !widget.hasOwner) {
      privateNote = "Events with no owner can't be private.";
    } else if (!draft.isPrivate && namesOtherPeople) {
      privateNote = 'Remove other people to make this event private.';
    } else if (widget.isNew && draft.isPrivate) {
      privateNote = 'Only you can see this.';
    } else {
      privateNote = null;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // The width that holds a label beside its field grows with the text
        // size, so large text stacks them in a dialog too (#4869).
        final wide =
            constraints.maxWidth >=
            MediaQuery.textScalerOf(
              context,
            ).scale(CalendarEventEditor.wideWidth);
        final gap = wide ? 10.0 : 14.0;
        final side = wide ? tokens.spacingLg : 20.0;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(side, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        _heading(draft.kind),
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: tokens.foreground,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('event_close'),
                    tooltip: 'Close',
                    onPressed: busy ? null : widget.onCancel,
                    icon: const Icon(QuarkIcons.close),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(side, 4, side, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: gap,
                  children: [
                    if (widget.isNew && !widget.isPlan)
                      EventKindPicker(
                        value: draft.kind,
                        onChanged: _selectKind,
                      ),
                    if (draft.kind.isSpecial)
                      OccasionEventFields(
                        draft: draft,
                        wide: wide,
                        isNew: widget.isNew,
                        nameController: _title,
                        yearController: _year,
                        phoneAlerts: widget.phoneAlerts,
                        people: widget.people,
                        me: widget.me,
                        yearError: widget.yearError,
                        photos: widget.photos,
                        onNameChanged: (name) =>
                            widget.onChanged(draft.copyWith(title: name)),
                        onDateChanged: (month, day) => widget.onChanged(
                          draft.withOccasionMonthDay(month, day),
                        ),
                        onYearChanged: (year) =>
                            widget.onChanged(draft.withOccasionYear(year)),
                        onPickReminderTime: draft.reminderMinutes == null
                            ? null
                            : () => _pickReminderTime(draft.reminderMinutes!),
                        onReminderChanged: (minutes) => widget.onChanged(
                          minutes == null
                              ? draft.copyWith(clearReminder: true)
                              : draft.copyWith(reminderMinutes: minutes),
                        ),
                      )
                    else ...[
                      // The hint names a new event's field and goes quiet
                      // once there is a title, so the field carries its own
                      // name for a screen reader (#2889).
                      Semantics(
                        label: 'Title',
                        child: TextField(
                          key: const ValueKey('event_title'),
                          controller: _title,
                          autofocus: widget.isNew,
                          // A long title wraps to a second line rather than
                          // scroll out of sight; Enter still finishes it.
                          minLines: 1,
                          maxLines: 2,
                          keyboardType: TextInputType.text,
                          textInputAction: TextInputAction.done,
                          textCapitalization: TextCapitalization.sentences,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w500,
                            color: tokens.foreground,
                          ),
                          decoration: const InputDecoration(
                            hintText: 'Add a title',
                          ),
                          onChanged: (title) =>
                              widget.onChanged(draft.copyWith(title: title)),
                        ),
                      ),
                      if (!widget.isNew && draft.isPrivate)
                        const EventPrivateNotice(),
                      ?widget.photos,
                      if (widget.people.length > 1)
                        EditorFieldRow(
                          label: 'Who',
                          icon: QuarkIcons.group_outlined,
                          wide: wide,
                          alignTop: true,
                          child: EventWhoPicker(
                            people: widget.people,
                            chosen: draft.people,
                            household: draft.household,
                            privateOnly: draft.isPrivate,
                            me: widget.me,
                            avatarBuilder: widget.avatarBuilder,
                            onEveryone: () =>
                                widget.onChanged(draft.forEveryone()),
                            onPerson: (name) =>
                                widget.onChanged(draft.withPersonToggled(name)),
                          ),
                        ),
                      if (showPrivacy)
                        EditorFieldRow(
                          label: 'Privacy',
                          icon: QuarkIcons.lock_outline,
                          wide: wide,
                          alignTop: true,
                          child: EventPrivateSwitch(
                            value: draft.isPrivate,
                            note: privateNote,
                            onChanged: canTogglePrivate
                                ? (on) => widget.onChanged(
                                    draft.copyWith(isPrivate: on),
                                  )
                                : null,
                          ),
                        ),
                      EditorFieldRow(
                        label: 'All day',
                        icon: QuarkIcons.schedule_rounded,
                        wide: wide,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          // The row's label is drawn beside the switch, not
                          // read with it, so the switch carries its own (#2603).
                          child: MergeSemantics(
                            child: Semantics(
                              label: 'All day',
                              child: Switch(
                                key: const ValueKey('event_all_day'),
                                value: draft.allDay,
                                onChanged: (on) =>
                                    widget.onChanged(draft.withAllDay(on)),
                              ),
                            ),
                          ),
                        ),
                      ),
                      EditorFieldRow(
                        label: 'Starts',
                        wide: wide,
                        child: Row(
                          spacing: 8,
                          children: [
                            Expanded(
                              flex: 4,
                              child: EditorPickerButton(
                                key: const ValueKey('event_start_date'),
                                value: wide
                                    ? CalendarLabels.date(draft.start)
                                    : CalendarLabels.dayTitleShort(draft.start),
                                semanticLabel: 'Start date',
                                onPressed: () => _pickDate(draft.start, true),
                              ),
                            ),
                            if (!draft.allDay)
                              Expanded(
                                flex: 3,
                                child: EditorPickerButton(
                                  key: const ValueKey('event_start_time'),
                                  value: CalendarLabels.time(
                                    draft.start,
                                    use24Hour: use24Hour,
                                  ),
                                  semanticLabel: 'Start time',
                                  onPressed: () => _pickTime(draft.start, true),
                                ),
                              ),
                          ],
                        ),
                      ),
                      EditorFieldRow(
                        label: 'Ends',
                        wide: wide,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 6,
                          children: [
                            Row(
                              spacing: 8,
                              children: [
                                Expanded(
                                  flex: 4,
                                  child: EditorPickerButton(
                                    key: const ValueKey('event_end_date'),
                                    value: wide
                                        ? CalendarLabels.date(draft.lastDate)
                                        : CalendarLabels.dayTitleShort(
                                            draft.lastDate,
                                          ),
                                    semanticLabel: 'End date',
                                    invalid: widget.timeError != null,
                                    onPressed: () =>
                                        _pickDate(draft.lastDate, false),
                                  ),
                                ),
                                if (!draft.allDay)
                                  Expanded(
                                    flex: 3,
                                    child: EditorPickerButton(
                                      key: const ValueKey('event_end_time'),
                                      value: CalendarLabels.time(
                                        draft.end,
                                        use24Hour: use24Hour,
                                      ),
                                      semanticLabel: 'End time',
                                      invalid: widget.timeError != null,
                                      onPressed: () =>
                                          _pickTime(draft.end, false),
                                    ),
                                  ),
                              ],
                            ),
                            if (widget.timeError != null)
                              Text(widget.timeError!, style: errorStyle),
                          ],
                        ),
                      ),
                      if (!widget.isPlan)
                        EditorFieldRow(
                          label: 'Repeat',
                          icon: QuarkIcons.event_repeat_outlined,
                          wide: wide,
                          alignTop: true,
                          child: RepeatPresetPicker(
                            value: draft.repeat,
                            interval: draft.repeatInterval,
                            weekdays: draft.repeatWeekdays,
                            monthlyBy: draft.repeatMonthlyBy,
                            start: draft.start,
                            until: draft.savedRepeatUntil,
                            customOpen:
                                _customRepeatOpen || draft.isCustomRepeat,
                            onPresetSelected: (repeat, interval) {
                              if (_customRepeatOpen) {
                                setState(() => _customRepeatOpen = false);
                              }
                              widget.onChanged(
                                draft.withRepeatPreset(
                                  repeat,
                                  interval: interval,
                                ),
                              );
                            },
                            onCustomSelected: () {
                              setState(() => _customRepeatOpen = true);
                              if (draft.repeat == CalendarRepeat.none) {
                                widget.onChanged(
                                  draft.withRepeatPreset(CalendarRepeat.weekly),
                                );
                              }
                            },
                            onIntervalChanged: (interval) => widget.onChanged(
                              draft.withRepeatInterval(interval),
                            ),
                            onUnitChanged: (unit) =>
                                widget.onChanged(draft.withRepeatUnit(unit)),
                            onWeekdayToggled: (wd) => widget.onChanged(
                              draft.withRepeatWeekdayToggled(wd),
                            ),
                            onMonthlyByChanged: (by) =>
                                widget.onChanged(draft.withRepeatMonthlyBy(by)),
                          ),
                        ),
                      if (draft.repeat != CalendarRepeat.none &&
                          !draft.hasUnknownRepeat)
                        EditorFieldRow(
                          label: 'Repeat ends',
                          wide: wide,
                          alignTop: true,
                          child: RepeatEndPicker(
                            value: draft.repeatUntil,
                            wide: wide,
                            error: widget.repeatError,
                            // On a date starts a month after the first
                            // occurrence, a date the field then changes.
                            onEndsChanged: (ends) => widget.onChanged(
                              ends
                                  ? draft.copyWith(
                                      repeatUntil: DateTime(
                                        draft.start.year,
                                        draft.start.month + 1,
                                        draft.start.day,
                                      ),
                                    )
                                  : draft.copyWith(clearRepeatUntil: true),
                            ),
                            onPickDate: () => _pickRepeatUntil(
                              draft.repeatUntil ?? draft.start,
                            ),
                          ),
                        ),
                      EditorFieldRow(
                        label: 'Remind me',
                        icon: QuarkIcons.notifications_outlined,
                        wide: wide,
                        alignTop: true,
                        child: ReminderPicker(
                          value: draft.reminderMinutes,
                          allDay: draft.allDay,
                          phoneAlerts: widget.phoneAlerts,
                          reminded: CalendarReminders.remindedLine(
                            accounts: widget.people,
                            people: draft.people,
                            household: draft.household,
                            me: widget.me,
                            isPrivate: draft.isPrivate,
                          ),
                          onPickTime: draft.reminderMinutes == null
                              ? null
                              : () => _pickReminderTime(draft.reminderMinutes!),
                          onChanged: (minutes) => widget.onChanged(
                            minutes == null
                                ? draft.copyWith(clearReminder: true)
                                : draft.copyWith(reminderMinutes: minutes),
                          ),
                        ),
                      ),
                      EditorFieldRow(
                        label: 'Color',
                        icon: QuarkIcons.palette_outlined,
                        wide: wide,
                        child: EventColorPicker(
                          value: draft.colorIndex,
                          onChanged: (index) => widget.onChanged(
                            draft.copyWith(colorIndex: index),
                          ),
                          onAutomatic: () => widget.onChanged(
                            draft.copyWith(automaticColor: true),
                          ),
                        ),
                      ),
                      EditorFieldRow(
                        label: 'Location',
                        icon: QuarkIcons.location_on_outlined,
                        wide: wide,
                        child: TextField(
                          key: const ValueKey('event_location'),
                          controller: _location,
                          decoration: const InputDecoration(
                            hintText: 'Add a location',
                            isDense: true,
                          ),
                          onChanged: (location) => widget.onChanged(
                            draft.copyWith(location: location),
                          ),
                        ),
                      ),
                      EditorFieldRow(
                        label: 'Notes',
                        icon: QuarkIcons.notes_rounded,
                        wide: wide,
                        alignTop: true,
                        child: TextField(
                          key: const ValueKey('event_notes'),
                          controller: _notes,
                          minLines: 2,
                          maxLines: 5,
                          decoration: const InputDecoration(
                            hintText: 'Add notes',
                            isDense: true,
                          ),
                          onChanged: (notes) =>
                              widget.onChanged(draft.copyWith(notes: notes)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: tokens.border)),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(side - 8, 12, side, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      if (widget.saveError != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Text(
                            widget.saveError!,
                            style: errorStyle.copyWith(fontSize: 13),
                          ),
                        ),
                      Row(
                        spacing: 8,
                        children: [
                          if (widget.onDelete != null && wide)
                            TextButton.icon(
                              key: const ValueKey('event_delete'),
                              onPressed: busy ? null : widget.onDelete,
                              style: TextButton.styleFrom(
                                foregroundColor: tokens.error,
                              ),
                              icon: const Icon(
                                QuarkIcons.delete_outline,
                                size: 18,
                              ),
                              label: const Text('Delete'),
                            ),
                          // A phone's row has no room for three labeled
                          // buttons: Delete keeps its glyph and tooltip.
                          if (widget.onDelete != null && !wide)
                            IconButton(
                              key: const ValueKey('event_delete'),
                              tooltip: 'Delete event',
                              onPressed: busy ? null : widget.onDelete,
                              color: tokens.error,
                              icon: const Icon(QuarkIcons.delete_outline),
                            ),
                          if (wide) const Spacer(),
                          if (wide)
                            OutlinedButton(
                              key: const ValueKey('event_cancel'),
                              onPressed: busy ? null : widget.onCancel,
                              child: const Text('Cancel'),
                            )
                          else
                            Expanded(
                              child: OutlinedButton(
                                key: const ValueKey('event_cancel'),
                                onPressed: busy ? null : widget.onCancel,
                                child: const Text('Cancel'),
                              ),
                            ),
                          if (wide)
                            FilledButton(
                              key: const ValueKey('event_save'),
                              onPressed: saveAction,
                              child: busy
                                  ? const QuarkLoader(size: 18)
                                  : saveLabel,
                            )
                          else
                            Expanded(
                              child: FilledButton(
                                key: const ValueKey('event_save'),
                                onPressed: saveAction,
                                child: busy
                                    ? const QuarkLoader(size: 18)
                                    : saveLabel,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
