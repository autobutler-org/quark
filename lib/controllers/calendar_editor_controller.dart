import 'package:flutter/foundation.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The event form's state while it is open (#1144, #4818): the draft, which
/// event it edits, whether a save is in flight, which scope question a
/// repeating event needs, and the errors to show.
///
/// It holds Save off until the draft keeps the rules a person can break: a
/// title, an end after the start, and a repeat that does not stop before the
/// first date. It words the last two and any failed save with `Errors`. Saving
/// and deleting go through the functions it is given, which are
/// `CalendarController`'s save and delete methods in the app.
class CalendarEditorController extends ChangeNotifier {
  CalendarEditorController({
    required CalendarEventDraft draft,
    required this.save,
    required this.delete,
    this.eventId,
    this.isOwner = true,
    this.hasOwner = true,
    this.me,
  }) : _initial = draft,
       _draft = draft,
       _savedRepeat = eventId == null ? null : draft.repeat;

  /// Saves a draft, as a new event or over [eventId]. [scope] is set when
  /// editing a repeating event (#4818).
  final Future<void> Function(
    CalendarEventDraft draft, {
    int? id,
    CalendarSeriesScope? scope,
  })
  save;

  /// Deletes event [eventId]. [scope] is set when deleting a repeating event
  /// (#4818).
  final Future<void> Function(int id, {CalendarSeriesScope? scope}) delete;

  /// The event edited, or null for a new one.
  final int? eventId;

  /// The draft the form opened with, used to detect what changed.
  final CalendarEventDraft _initial;

  /// Whether the signed-in account owns this event (#4840).
  final bool isOwner;

  /// Whether this event has an owner (#4840).
  final bool hasOwner;

  /// The signed-in account's username, used to validate private events.
  final String? me;

  /// The repeat the event was saved with, which says whether an edit or delete
  /// targets a repeating series.
  final CalendarRepeat? _savedRepeat;

  CalendarEventDraft _draft;
  bool _isSaving = false;
  String? _saveError;

  CalendarEventDraft get draft => _draft;
  bool get isNew => eventId == null;
  bool get isSaving => _isSaving;

  /// Whether this edits a saved repeating event.
  bool get editsSeries =>
      _savedRepeat != null && _savedRepeat != CalendarRepeat.none;

  /// Whether the occurrence's start or end changed since opening.
  bool get dateOrTimeChanged =>
      _draft.start != _initial.start || _draft.end != _initial.end;

  /// Whether the repeat rule or repeat end date changed since opening.
  bool get repeatRuleChanged =>
      _draft.repeat != _initial.repeat ||
      _draft.repeatInterval != _initial.repeatInterval ||
      !listEquals(
        CalendarEventDraft.canonicalWeekdays(_draft.repeatWeekdays),
        CalendarEventDraft.canonicalWeekdays(_initial.repeatWeekdays),
      ) ||
      _draft.repeatMonthlyBy != _initial.repeatMonthlyBy ||
      !_sameDate(_draft.savedRepeatUntil, _initial.savedRepeatUntil);

  bool get _otherFieldsChanged =>
      _draft.title.trim() != _initial.title.trim() ||
      _draft.kind != _initial.kind ||
      _draft.occasionYear.trim() != _initial.occasionYear.trim() ||
      _draft.allDay != _initial.allDay ||
      _draft.reminderMinutes != _initial.reminderMinutes ||
      _draft.colorIndex != _initial.colorIndex ||
      _draft.location.trim() != _initial.location.trim() ||
      _draft.notes != _initial.notes ||
      _draft.household != _initial.household ||
      _draft.isPrivate != _initial.isPrivate ||
      !setEquals(_draft.people.toSet(), _initial.people.toSet()) ||
      repeatRuleChanged;

  /// Whether any saved field differs from what the form opened with.
  bool get hasChanges => dateOrTimeChanged || _otherFieldsChanged;

  /// Whether Save should ask which occurrences to change: true when editing a
  /// saved repeating event with changes (#4818).
  bool get needsSaveScope => editsSeries && hasChanges;

  /// Whether the Save scope dialog offers "This event": false when the repeat
  /// rule itself changed, since a single occurrence cannot carry a repeat rule
  /// (#4818).
  bool get offersThisEventOnSave => !repeatRuleChanged;

  /// Which choice the Save scope dialog starts focused on for keyboard use:
  /// "This event" when only that day's date or times changed, otherwise
  /// "This and following" (#4818).
  CalendarSeriesScope get defaultSaveScope =>
      dateOrTimeChanged && !_otherFieldsChanged
      ? CalendarSeriesScope.one
      : CalendarSeriesScope.following;

  /// Whether Save can be pressed: the draft's repeat is known, it has a title,
  /// ends after it starts, stops repeating no earlier than its first date, and
  /// no save is in flight.
  bool get canSave =>
      !_draft.hasUnknownRepeat &&
      _draft.title.trim().isNotEmpty &&
      _draft.hasValidYear &&
      _draft.endsAfterStart &&
      _draft.repeatEndsInTime &&
      !(_draft.isPrivate &&
          ((!isNew && (!isOwner || !hasOwner)) ||
              _draft.namesOtherPeople(me))) &&
      !_isSaving;

  /// The times' error. An end before the start shows at once: the pickers
  /// make it easy to do by accident.
  String? get timeError =>
      _draft.endsAfterStart ? null : Errors.calendarEndBeforeStart;

  /// The repeat's end error, shown at once like [timeError]: moving the start
  /// can leave the end behind it.
  String? get repeatError =>
      _draft.repeatEndsInTime ? null : Errors.calendarRepeatEndsBeforeStart;

  /// The optional year's error on a birthday or anniversary, or null (#4820).
  String? get yearError => switch (_draft.yearIssue) {
    CalendarYearIssue.invalid => Errors.calendarInvalidYear,
    CalendarYearIssue.notLeapYear => Errors.calendarNotLeapYear,
    null => null,
  };

  /// A failed save's or delete's sentence, or null.
  String? get saveError => _saveError;

  /// Takes the form's latest draft. An event with an unknown repeat cannot be
  /// edited in place so its rule is never silently dropped (#4815).
  void update(CalendarEventDraft draft) {
    if (_draft.hasUnknownRepeat) return;
    _draft = draft;
    _saveError = null;
    notifyListeners();
  }

  /// Saves the draft if it keeps the rules. True when it was saved (or had no
  /// changes on a repeating event) and the form can close.
  Future<bool> submit({CalendarSeriesScope? scope}) async {
    if (!canSave) return false;
    if (editsSeries && !hasChanges) return true;
    return _run(
      () => save(_draft, id: eventId, scope: scope),
      'save the event',
    );
  }

  /// Deletes the event. True when it is gone and the form can close.
  Future<bool> remove({CalendarSeriesScope? scope}) async {
    final id = eventId;
    if (id == null) return false;
    return _run(() => delete(id, scope: scope), 'delete the event');
  }

  Future<bool> _run(Future<void> Function() action, String words) async {
    _isSaving = true;
    _saveError = null;
    notifyListeners();
    try {
      await action();
      return true;
    } catch (e) {
      _saveError = Errors.message(e, words);
      return false;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  static bool _sameDate(DateTime? a, DateTime? b) {
    if (a == null || b == null) return a == b;
    return CalendarDates.isSameDay(a, b);
  }
}
