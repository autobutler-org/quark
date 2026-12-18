import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The open event form: its checks, its scope decisions for repeating events
/// (#4818), its saves and deletes, and their errors.
void main() {
  final draft = CalendarEventDraft.at(DateTime(2026, 9, 17, 16));

  CalendarEditorController editor({
    int? eventId,
    CalendarEventDraft? start,
    Object? failWith,
    List<(CalendarEventDraft, int?, CalendarSeriesScope?)>? saved,
    List<(int, CalendarSeriesScope?)>? deleted,
  }) => CalendarEditorController(
    draft: start ?? draft,
    eventId: eventId,
    save: (d, {id, scope}) async {
      if (failWith != null) throw failWith;
      saved?.add((d, id, scope));
    },
    delete: (id, {scope}) async {
      if (failWith != null) throw failWith;
      deleted?.add((id, scope));
    },
  );

  test('Save waits for a title and an end after the start', () async {
    final saved = <(CalendarEventDraft, int?, CalendarSeriesScope?)>[];
    final e = editor(saved: saved);
    expect(e.canSave, isFalse);
    expect(await e.submit(), isFalse);
    e.update(draft.copyWith(title: '  '));
    expect(e.canSave, isFalse);
    e.update(draft.copyWith(title: 'Piano'));
    expect(e.canSave, isTrue);
    e.update(e.draft.withEndTime(15, 0));
    expect(e.canSave, isFalse);
    expect(saved, isEmpty);
  });

  test('an end before the start is flagged at once', () {
    final e = editor();
    e.update(draft.withEndTime(15, 0));
    expect(e.timeError, Errors.calendarEndBeforeStart);
  });

  test('a repeat that ends before the event starts holds Save', () {
    final e = editor();
    final weekly = draft.copyWith(
      title: 'Piano',
      repeat: CalendarRepeat.weekly,
      repeatUntil: DateTime(2026, 12, 17),
    );
    e.update(weekly);
    expect(e.canSave, isTrue);
    expect(e.repeatError, isNull);
    e.update(weekly.copyWith(repeatUntil: DateTime(2026, 9, 16)));
    expect(e.canSave, isFalse);
    expect(e.repeatError, Errors.calendarRepeatEndsBeforeStart);
    // Ending on its first day is one occurrence, not an error.
    e.update(weekly.copyWith(repeatUntil: DateTime(2026, 9, 17)));
    expect(e.canSave, isTrue);
  });

  test('saves a new event, then an edit over its id', () async {
    final saved = <(CalendarEventDraft, int?, CalendarSeriesScope?)>[];
    final created = editor(saved: saved)
      ..update(draft.copyWith(title: 'Piano'));
    expect(await created.submit(), isTrue);
    expect(created.isNew, isTrue);

    final edited = editor(eventId: 7, saved: saved)
      ..update(draft.copyWith(title: 'Piano lesson'));
    expect(await edited.submit(), isTrue);
    expect(saved.map((s) => s.$2), [null, 7]);
    expect(saved.last.$1.title, 'Piano lesson');
  });

  test('a failed save is worded and keeps the form open', () async {
    final e = editor(failWith: Exception('save failed'))
      ..update(draft.copyWith(title: 'Piano'));
    expect(await e.submit(), isFalse);
    expect(e.saveError, "Couldn't save the event.");
    expect(e.isSaving, isFalse);
    e.update(e.draft.copyWith(title: 'Piano!'));
    expect(e.saveError, isNull);
  });

  test('deletes only a saved event', () async {
    final deleted = <(int, CalendarSeriesScope?)>[];
    expect(await editor(deleted: deleted).remove(), isFalse);
    expect(await editor(eventId: 7, deleted: deleted).remove(), isTrue);
    expect(deleted, [(7, null)]);
    final failing = editor(eventId: 7, failWith: Exception('delete failed'));
    expect(await failing.remove(), isFalse);
    expect(failing.saveError, "Couldn't delete the event.");
  });

  test('knows when an edit reaches a whole series', () {
    final weekly = draft.copyWith(repeat: CalendarRepeat.weekly);
    expect(editor(eventId: 7, start: weekly).editsSeries, isTrue);
    expect(editor(start: weekly).editsSeries, isFalse);
    expect(editor(eventId: 7).editsSeries, isFalse);
  });

  group('repeating event scope decisions (#4818)', () {
    final weekly = draft.copyWith(
      title: 'Soccer practice',
      repeat: CalendarRepeat.weekly,
    );

    test(
      'asks no scope when nothing changed and closes without saving',
      () async {
        final saved = <(CalendarEventDraft, int?, CalendarSeriesScope?)>[];
        final e = editor(eventId: 7, start: weekly, saved: saved);
        expect(e.hasChanges, isFalse);
        expect(e.needsSaveScope, isFalse);
        expect(await e.submit(), isTrue);
        expect(saved, isEmpty);

        // Whitespace-only title change counts as unchanged.
        e.update(weekly.copyWith(title: '  Soccer practice  '));
        expect(e.hasChanges, isFalse);
        expect(e.needsSaveScope, isFalse);
      },
    );

    test('focuses "This event" when only date or times changed', () {
      final e = editor(eventId: 7, start: weekly);
      e.update(weekly.withStartTime(17, 0));
      expect(e.needsSaveScope, isTrue);
      expect(e.offersThisEventOnSave, isTrue);
      expect(e.defaultSaveScope, CalendarSeriesScope.one);

      e.update(weekly.withEndTime(18, 0));
      expect(e.defaultSaveScope, CalendarSeriesScope.one);

      e.update(weekly.withStartDate(DateTime(2026, 9, 18)));
      expect(e.defaultSaveScope, CalendarSeriesScope.one);
    });

    test('focuses "This and following" when other fields changed', () {
      final e = editor(eventId: 7, start: weekly);
      e.update(weekly.copyWith(title: 'Indoor practice'));
      expect(e.needsSaveScope, isTrue);
      expect(e.offersThisEventOnSave, isTrue);
      expect(e.defaultSaveScope, CalendarSeriesScope.following);

      // Even when combined with a time change.
      e.update(weekly.withStartTime(17, 0).copyWith(location: 'Community gym'));
      expect(e.offersThisEventOnSave, isTrue);
      expect(e.defaultSaveScope, CalendarSeriesScope.following);
    });

    test('omits "This event" when the repeat rule itself changed', () {
      final e = editor(eventId: 7, start: weekly);

      // Preset changed to daily.
      e.update(weekly.copyWith(repeat: CalendarRepeat.daily));
      expect(e.needsSaveScope, isTrue);
      expect(e.repeatRuleChanged, isTrue);
      expect(e.offersThisEventOnSave, isFalse);
      expect(e.defaultSaveScope, CalendarSeriesScope.following);

      // Interval changed.
      e.update(weekly.withRepeatInterval(2));
      expect(e.repeatRuleChanged, isTrue);
      expect(e.offersThisEventOnSave, isFalse);

      // Weekdays changed.
      e.update(weekly.withRepeatWeekdayToggled(DateTime.tuesday));
      expect(e.repeatRuleChanged, isTrue);
      expect(e.offersThisEventOnSave, isFalse);

      // Preset turned off.
      e.update(weekly.copyWith(repeat: CalendarRepeat.none));
      expect(e.offersThisEventOnSave, isFalse);

      // Repeat end date added.
      e.update(weekly.copyWith(repeatUntil: DateTime(2026, 12, 31)));
      expect(e.repeatRuleChanged, isTrue);
      expect(e.offersThisEventOnSave, isFalse);
      expect(e.defaultSaveScope, CalendarSeriesScope.following);
    });

    test('forwards scope to save and delete', () async {
      final saved = <(CalendarEventDraft, int?, CalendarSeriesScope?)>[];
      final deleted = <(int, CalendarSeriesScope?)>[];
      final e = editor(
        eventId: 7,
        start: weekly,
        saved: saved,
        deleted: deleted,
      )..update(weekly.copyWith(title: 'Updated practice'));

      expect(await e.submit(scope: CalendarSeriesScope.one), isTrue);
      expect(saved.single.$3, CalendarSeriesScope.one);

      expect(await e.remove(scope: CalendarSeriesScope.following), isTrue);
      expect(deleted.single, (7, CalendarSeriesScope.following));
    });
  });

  test('refuses edits and saves on an unknown repeat rule (#4815)', () async {
    final saved = <(CalendarEventDraft, int?, CalendarSeriesScope?)>[];
    final deleted = <(int, CalendarSeriesScope?)>[];
    final unknown = draft.copyWith(
      title: 'Future rule',
      repeat: CalendarRepeat.unknown,
    );
    final e = editor(
      eventId: 9,
      start: unknown,
      saved: saved,
      deleted: deleted,
    );
    expect(e.canSave, isFalse);
    expect(e.editsSeries, isTrue);
    e.update(unknown.copyWith(title: 'Changed', repeat: CalendarRepeat.none));
    expect(e.draft.repeat, CalendarRepeat.unknown);
    expect(e.draft.title, 'Future rule');
    expect(await e.submit(), isFalse);
    expect(saved, isEmpty);
    expect(await e.remove(), isTrue);
    expect(deleted, [(9, null)]);
  });

  test('validates optional year on birthdays and anniversaries (#4820)', () {
    final birthday = draft.withKind(CalendarEventKind.birthday);
    final e = editor(start: birthday);
    expect(e.canSave, isFalse); // blank name
    expect(e.yearError, isNull);

    e.update(e.draft.copyWith(title: 'Ada'));
    expect(e.canSave, isTrue);
    expect(e.yearError, isNull);

    e.update(e.draft.withOccasionYear('201'));
    expect(e.canSave, isFalse);
    expect(e.yearError, Errors.calendarInvalidYear);

    e.update(e.draft.withOccasionMonthDay(2, 29).withOccasionYear('2025'));
    expect(e.canSave, isFalse);
    expect(e.yearError, Errors.calendarNotLeapYear);

    e.update(e.draft.withOccasionYear('2020'));
    expect(e.canSave, isTrue);
    expect(e.yearError, isNull);
  });

  test('enforces private event owner and people constraints (#4840)', () {
    final base = draft.copyWith(title: 'Secret', people: ['ada']);
    final validNew = CalendarEditorController(
      draft: base.copyWith(isPrivate: true),
      me: 'ada',
      save: (d, {id, scope}) async {},
      delete: (id, {scope}) async {},
    );
    expect(validNew.canSave, isTrue);

    final withOtherPerson = CalendarEditorController(
      draft: base.copyWith(isPrivate: true, people: ['ada', 'sam']),
      me: 'ada',
      save: (d, {id, scope}) async {},
      delete: (id, {scope}) async {},
    );
    expect(withOtherPerson.canSave, isFalse);

    final withHousehold = CalendarEditorController(
      draft: base.forEveryone().copyWith(isPrivate: true),
      me: 'ada',
      save: (d, {id, scope}) async {},
      delete: (id, {scope}) async {},
    );
    expect(withHousehold.canSave, isFalse);

    final unowned = CalendarEditorController(
      draft: base.copyWith(isPrivate: true),
      eventId: 9,
      isOwner: false,
      hasOwner: false,
      me: 'ada',
      save: (d, {id, scope}) async {},
      delete: (id, {scope}) async {},
    );
    expect(unowned.canSave, isFalse);

    final notOwner = CalendarEditorController(
      draft: base.copyWith(isPrivate: true),
      eventId: 9,
      isOwner: false,
      hasOwner: true,
      me: 'ada',
      save: (d, {id, scope}) async {},
      delete: (id, {scope}) async {},
    );
    expect(notOwner.canSave, isFalse);

    final turnedOff = CalendarEditorController(
      draft: base.copyWith(isPrivate: false, people: ['sam']),
      eventId: 9,
      isOwner: true,
      hasOwner: true,
      me: 'ada',
      save: (d, {id, scope}) async {},
      delete: (id, {scope}) async {},
    );
    expect(turnedOff.canSave, isTrue);
  });
}
