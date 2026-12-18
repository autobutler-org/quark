import 'dart:ui' show SemanticsAction;

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The event form: every field reports its change, the caller's errors show,
/// and the actions call back.
final _draft = CalendarEventDraft(
  title: 'Piano lesson',
  start: DateTime(2026, 9, 17, 16),
  end: DateTime(2026, 9, 17, 17),
);

class _Harness {
  CalendarEventDraft? changed;
  var saves = 0;
  var cancels = 0;
  var deletes = 0;

  Widget editor({
    CalendarEventDraft? draft,
    bool isNew = false,
    bool withDelete = true,
    bool isSaving = false,
    bool canSave = true,
    String? timeError,
    String? repeatError,
    String? yearError,
    String? saveError,
    List<String> people = const [],
    String? me,
    bool isOwner = true,
    bool hasOwner = true,
  }) => CalendarEventEditor(
    draft: draft ?? _draft,
    people: people,
    me: me,
    isOwner: isOwner,
    hasOwner: hasOwner,
    isNew: isNew,
    isSaving: isSaving,
    timeError: timeError,
    repeatError: repeatError,
    yearError: yearError,
    saveError: saveError,
    onChanged: (d) => changed = d,
    onSave: canSave ? () => saves++ : null,
    onCancel: () => cancels++,
    onDelete: withDelete ? () => deletes++ : null,
  );
}

void main() {
  testBothViewports('shows the draft in its fields', (tester, size) async {
    await pumpAt(tester, _Harness().editor(), size: size);
    expect(find.text('Edit event'), findsOneWidget);
    expect(find.text('Piano lesson'), findsOneWidget);
    expect(find.text('4:00 PM'), findsOneWidget);
    expect(find.text('5:00 PM'), findsOneWidget);
    expect(
      find.text(
        'Shows in Upcoming, and as an alert on phones with the Quark app.',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  // #4845: the line under the reminder says whether this phone alerts.
  for (final alerts in CalendarPhoneAlerts.values) {
    testWidgets('notes the reminder for ${alerts.name}', (tester) async {
      await pumpAt(
        tester,
        CalendarEventEditor(
          draft: _draft,
          phoneAlerts: alerts,
          onChanged: (_) {},
          onCancel: () {},
        ),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('event_remind_note')))
            .data,
        alerts.note,
      );
    });
  }

  // #4857: with a reminder set, the line above the alert note names whoever
  // else the reminder goes to, and says nothing when it is only the editor's.
  testBothViewports('says who else is reminded', (tester, size) async {
    Widget form(CalendarEventDraft draft) => CalendarEventEditor(
      draft: draft,
      people: const ['ada', 'sam'],
      me: 'ada',
      onChanged: (_) {},
      onCancel: () {},
    );
    String? line() {
      final found = find.byKey(const ValueKey('event_remind_who'));
      return found.evaluate().isEmpty ? null : tester.widget<Text>(found).data;
    }

    final reminded = _draft.copyWith(reminderMinutes: 15);
    await pumpAt(tester, form(reminded.copyWith(people: ['sam'])), size: size);
    expect(line(), 'sam will be reminded.');
    await pumpAt(tester, form(reminded.copyWith(people: ['ada'])), size: size);
    expect(line(), isNull);
    await pumpAt(tester, form(reminded.forEveryone()), size: size);
    expect(line(), 'Everyone will be reminded.');
    await pumpAt(
      tester,
      form(reminded.copyWith(people: ['sam']).copyWith(clearReminder: true)),
      size: size,
    );
    expect(line(), isNull, reason: 'no reminder, nobody reminded');
    expect(tester.takeException(), isNull);
  });

  // #2889: the title field is named "Title" whether or not it holds one. Its
  // hint goes quiet once there is a title, which left an edit's field with
  // nothing for a screen reader to call it.
  for (final isNew in [true, false]) {
    testBothViewports(
      'names the title field when ${isNew ? 'new' : 'editing'}',
      (tester, size) async {
        final handle = tester.ensureSemantics();
        final draft = isNew ? _draft.copyWith(title: '') : _draft;
        await pumpAt(
          tester,
          _Harness().editor(draft: draft, isNew: isNew),
          size: size,
        );
        final data = tester
            .getSemantics(
              find.descendant(
                of: find.byKey(const ValueKey('event_title')),
                matching: find.byType(EditableText),
              ),
            )
            .getSemanticsData();
        expect(data.flagsCollection.isTextField, isTrue);
        // A new event's empty field still reads its hint after the name.
        expect(data.label, isNew ? 'Title\nAdd a title' : 'Title');
        expect(data.value, draft.title);
        handle.dispose();
      },
    );
  }

  testWidgets('typing a title reports the new draft', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.editor());
    await tester.enterText(find.byKey(const ValueKey('event_title')), 'Piano');
    expect(h.changed?.title, 'Piano');
    expect(h.changed?.start, _draft.start);
  });

  testWidgets('all day hides the times and reports the switch', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.editor());
    await tester.tap(find.byKey(const ValueKey('event_all_day')));
    expect(h.changed?.allDay, isTrue);

    await pumpAt(tester, h.editor(draft: h.changed));
    expect(find.byKey(const ValueKey('event_start_time')), findsNothing);
    expect(find.byKey(const ValueKey('event_end_time')), findsNothing);
    expect(find.byKey(const ValueKey('event_remind_900')), findsOneWidget);
    expect(find.text('Day before, 9 AM'), findsOneWidget);
  });

  testWidgets('repeat, reminder and color report their picks', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.editor());

    await tester.tap(find.byKey(const ValueKey('event_repeat_weekly')));
    expect(h.changed?.repeat, CalendarRepeat.weekly);

    final remind = find.byKey(const ValueKey('event_remind_15'));
    await tester.ensureVisible(remind);
    await tester.tap(remind);
    expect(h.changed?.reminderMinutes, 15);

    final color = find.byKey(const ValueKey('event_color_3'));
    await tester.ensureVisible(color);
    await tester.tap(color);
    expect(h.changed?.colorIndex, 3);
  });

  // #4838: a new event's color starts on Automatic, written out and
  // checked, and picking it again after a swatch leaves the color to the
  // event's people.
  testBothViewports('the color starts on Automatic', (tester, size) async {
    final h = _Harness();
    await pumpAt(tester, h.editor(isNew: true), size: size);
    final automatic = find.byKey(const ValueKey('event_color_auto'));
    await tester.ensureVisible(automatic);
    expect(find.text('Automatic'), findsOneWidget);
    expect(
      find.descendant(of: automatic, matching: find.byIcon(QuarkIcons.check)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await pumpAt(tester, h.editor(draft: _draft.copyWith(colorIndex: 2)));
    await tester.ensureVisible(automatic);
    expect(
      find.descendant(of: automatic, matching: find.byIcon(QuarkIcons.check)),
      findsNothing,
    );
    await tester.tap(automatic);
    expect(h.changed, isNotNull);
    expect(h.changed!.colorIndex, isNull);
  });

  testWidgets('turning a reminder off clears it', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.editor(draft: _draft.copyWith(reminderMinutes: 30)));
    final off = find.byKey(const ValueKey('event_remind_off'));
    await tester.ensureVisible(off);
    await tester.tap(off);
    expect(h.changed, isNotNull);
    expect(h.changed!.reminderMinutes, isNull);
  });

  testBothViewports('a timed event offers six reminder choices', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _Harness().editor(), size: size);
    for (final key in ['off', '0', '15', '60', '1440', '10080']) {
      expect(find.byKey(ValueKey('event_remind_$key')), findsOneWidget);
    }
    for (final label in [
      'None',
      'At start',
      '15 min',
      '1 hour',
      '1 day',
      '1 week',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('event_remind_5')), findsNothing);
    expect(find.byKey(const ValueKey('event_remind_30')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('keeps a saved reminder it does not offer', (
    tester,
    size,
  ) async {
    for (final (minutes, label) in [(30, '30 min'), (2880, '2 days')]) {
      final h = _Harness();
      await pumpAt(
        tester,
        h.editor(draft: _draft.copyWith(reminderMinutes: minutes)),
        size: size,
      );
      expect(find.byKey(ValueKey('event_remind_$minutes')), findsOneWidget);
      expect(find.text(label), findsOneWidget);
      expect(h.changed, isNull);
    }
  });

  // #2522: an all-day reminder's time of day is picked per event.
  final allDay = CalendarEventDraft.allDayOn(DateTime(2026, 9, 17));

  testBothViewports('an all-day event with no reminder has no time button', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _Harness().editor(draft: allDay), size: size);
    expect(find.byKey(const ValueKey('event_remind_-540')), findsOneWidget);
    expect(find.byKey(const ValueKey('event_remind_900')), findsOneWidget);
    expect(find.byKey(const ValueKey('event_remind_time')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a timed event has no reminder time button', (tester) async {
    await pumpAt(
      tester,
      _Harness().editor(draft: _draft.copyWith(reminderMinutes: 15)),
    );
    expect(find.byKey(const ValueKey('event_remind_time')), findsNothing);
  });

  testBothViewports('an all-day reminder shows its saved time of day', (
    tester,
    size,
  ) async {
    // The day before at 2:30 PM.
    final h = _Harness();
    await pumpAt(
      tester,
      h.editor(draft: allDay.copyWith(reminderMinutes: 570)),
      size: size,
    );
    expect(find.text('Day before, 2:30 PM'), findsOneWidget);
    expect(find.text('On the day, 2:30 PM'), findsOneWidget);
    expect(find.byKey(const ValueKey('event_remind_1440')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('event_remind_time')),
        matching: find.text('2:30 PM'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // Switching the day keeps the time.
    final onTheDay = find.byKey(const ValueKey('event_remind_-870'));
    await tester.ensureVisible(onTheDay);
    await tester.tap(onTheDay);
    expect(h.changed?.reminderMinutes, -870);
  });

  testWidgets('picking a reminder time keeps its day', (tester) async {
    final h = _Harness();
    await pumpAt(
      tester,
      h.editor(draft: allDay.copyWith(reminderMinutes: 900)),
    );
    final time = find.byKey(const ValueKey('event_remind_time'));
    await tester.ensureVisible(time);
    await tester.tap(time);
    await tester.pumpAndSettle();
    // The picker opens on the saved 9:00 AM; switching to PM makes it 9 PM
    // the day before.
    await tester.tap(find.text('PM'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(h.changed?.reminderMinutes, 180);
  });

  testWidgets('describes a repeating series without the old all-repeats note', (
    tester,
  ) async {
    await pumpAt(
      tester,
      _Harness().editor(draft: _draft.copyWith(repeat: CalendarRepeat.weekly)),
    );
    expect(find.text('Every week on Thursday.'), findsOneWidget);
    expect(find.textContaining('Changes apply to every repeat'), findsNothing);
  });

  testWidgets('shows the errors the caller composed', (tester) async {
    final early = _draft.copyWith(
      repeat: CalendarRepeat.weekly,
      repeatUntil: DateTime(2026, 9, 1),
    );
    await pumpAt(
      tester,
      _Harness().editor(
        draft: early,
        timeError: 'The event has to end after it starts.',
        saveError: "Couldn't save the event.",
        repeatError: 'Too early.',
      ),
    );
    expect(find.text('The event has to end after it starts.'), findsOneWidget);
    expect(find.text("Couldn't save the event."), findsOneWidget);
    expect(find.text('Too early.'), findsOneWidget);
  });

  testWidgets('Save, Cancel, close and Delete call back', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.editor());
    await tester.tap(find.byKey(const ValueKey('event_save')));
    await tester.tap(find.byKey(const ValueKey('event_cancel')));
    await tester.tap(find.byKey(const ValueKey('event_close')));
    await tester.tap(find.byKey(const ValueKey('event_delete')));
    expect((h.saves, h.cancels, h.deletes), (1, 2, 1));
  });

  testWidgets('a new event has no Delete', (tester) async {
    await pumpAt(tester, _Harness().editor(isNew: true, withDelete: false));
    expect(find.text('New event'), findsOneWidget);
    expect(find.byKey(const ValueKey('event_delete')), findsNothing);
  });

  testWidgets('waits while saving', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.editor(isSaving: true));
    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('event_save')));
    await tester.tap(find.byKey(const ValueKey('event_cancel')));
    expect((h.saves, h.cancels), (0, 0));
  });

  testWidgets('Save waits for a draft the caller can save', (tester) async {
    await pumpAt(tester, _Harness().editor(canSave: false));
    final save = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('event_save')),
    );
    expect(save.onPressed, isNull);
  });

  testWidgets('a one-off event has no repeat end', (tester) async {
    await pumpAt(tester, _Harness().editor());
    expect(find.text('Repeat ends'), findsNothing);
    expect(find.byKey(const ValueKey('event_repeat_ends_on')), findsNothing);
  });

  testBothViewports('a repeating event can end on a date, or never', (
    tester,
    size,
  ) async {
    final h = _Harness();
    final weekly = _draft.copyWith(repeat: CalendarRepeat.weekly);
    await pumpAt(tester, h.editor(draft: weekly), size: size);
    expect(find.text('Repeat ends'), findsOneWidget);
    expect(find.byKey(const ValueKey('event_repeat_until')), findsNothing);

    final endsOn = find.byKey(const ValueKey('event_repeat_ends_on'));
    await tester.ensureVisible(endsOn);
    await tester.tap(endsOn);
    // On a date starts a month after the first occurrence.
    expect(h.changed?.repeatUntil, DateTime(2026, 10, 17));
    expect(h.changed?.repeat, CalendarRepeat.weekly);

    await pumpAt(tester, h.editor(draft: h.changed), size: size);
    expect(find.byKey(const ValueKey('event_repeat_until')), findsOneWidget);
    expect(
      find.text('Every week on Thursday until Oct 17, 2026.'),
      findsOneWidget,
    );

    final endsNever = find.byKey(const ValueKey('event_repeat_ends_never'));
    await tester.ensureVisible(endsNever);
    await tester.tap(endsNever);
    expect(h.changed?.repeatUntil, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the repeat end opens a date picker from its value', (
    tester,
  ) async {
    final h = _Harness();
    final ending = _draft.copyWith(
      repeat: CalendarRepeat.daily,
      repeatUntil: DateTime(2026, 9, 30),
    );
    await pumpAt(tester, h.editor(draft: ending));
    await tester.ensureVisible(
      find.byKey(const ValueKey('event_repeat_until')),
    );
    await tester.tap(find.byKey(const ValueKey('event_repeat_until')));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('25'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(h.changed?.repeatUntil, DateTime(2026, 9, 25));
  });

  testLargeText('the repeat end fits at large text', (tester, size) async {
    final ending = _draft.copyWith(
      repeat: CalendarRepeat.monthly,
      repeatUntil: DateTime(2027, 9, 17),
    );
    await pumpAt(
      tester,
      _Harness().editor(draft: ending, repeatError: 'Too early.'),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });

  testBothViewports('the repeat end meets the tap target guidelines', (
    tester,
    size,
  ) async {
    final ending = _draft.copyWith(
      repeat: CalendarRepeat.weekly,
      repeatUntil: DateTime(2026, 12, 17),
    );
    await pumpAt(tester, _Harness().editor(draft: ending), size: size);
    final handle = tester.ensureSemantics();
    final until = tester.getSemantics(
      find.byKey(const ValueKey('event_repeat_until')),
    );
    expect(until.label, startsWith('Last repeat, '));
    expect(until.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(until.rect.height, greaterThanOrEqualTo(48));
    handle.dispose();
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, _Harness().editor(), size: size);
    final handle = tester.ensureSemantics();

    // The switch is named, and the pickers can be pressed by a screen
    // reader, not only announced (#2603).
    expect(
      tester.getSemantics(find.byKey(const ValueKey('event_all_day'))).label,
      'All day',
    );
    final start = tester.getSemantics(
      find.byKey(const ValueKey('event_start_date')),
    );
    expect(start.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(start.rect.height, greaterThanOrEqualTo(48));
    handle.dispose();
    await expectTapTargetGuidelines(tester);
  });

  // The form at the width it is shown at: a phone's sheet, or a desktop's
  // dialog, which is at most 520 wide.
  Widget shown(Widget editor, Size size) => Center(
    child: SizedBox(
      width: size == narrowViewport ? size.width : 520,
      child: editor,
    ),
  );

  const long =
      'Parent–teacher conference with Ms. Abernathy-Richardson about the '
      'field trip';

  testTextScales('holds together', (tester, size) async {
    final draft = _draft.copyWith(
      title: long,
      repeat: CalendarRepeat.monthly,
      repeatUntil: DateTime(2027, 9, 17),
      reminderMinutes: 30,
      location: 'Lincoln Elementary School, room 214',
    );
    await pumpAt(
      tester,
      shown(
        _Harness().editor(
          draft: draft,
          timeError: 'The event ends before it starts.',
          saveError: 'Couldn\'t save the event.',
        ),
        size,
      ),
      size: size,
    );
    // The title wraps to two lines at most, never one word per line.
    final title = find.descendant(
      of: find.byKey(const ValueKey('event_title')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(title).maxLines, 2);
    final editable = tester.state<EditableTextState>(title).renderEditable;
    expect(
      editable.size.height / editable.preferredLineHeight,
      closeTo(2, 0.1),
    );
    await expectHoldsTogether(tester, size);
  });

  testTextScales('stacks a label over its field when they no longer fit '
      'side by side', (tester, size) async {
    await pumpAt(tester, shown(_Harness().editor(), size), size: size);
    final scale = MediaQuery.textScalerOf(
      tester.element(find.byType(CalendarEventEditor)),
    ).scale(1);
    for (final label in ['Starts', 'Repeat', 'Remind me', 'Location']) {
      final text = tester.renderObject<RenderParagraph>(find.text(label));
      expect(text.didExceedMaxLines, isFalse, reason: label);
      expect(
        text.size.width,
        greaterThanOrEqualTo(text.getMaxIntrinsicWidth(double.infinity) - 0.5),
        reason: label,
      );
    }
    // At twice the size a 520-wide dialog has no room beside the labels.
    final labelLeft = tester.getTopLeft(find.text('Location')).dx;
    final field = tester.getTopLeft(
      find.byKey(const ValueKey('event_location')),
    );
    if (scale >= largeTextScale || size == narrowViewport) {
      expect(field.dx, lessThan(labelLeft + 24));
    }
  });

  // #4835: the Who row.
  group('who it is for', () {
    const household = ['ada', 'sam', 'lee'];
    final forAda = _draft.copyWith(people: ['ada']);

    testBothViewports('offers Everyone and each person, the chosen ones on', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        _Harness().editor(draft: forAda, people: household),
        size: size,
      );
      bool on(String key) => tester
          .widget<FilterChip>(find.byKey(ValueKey('event_who_$key')))
          .selected;
      expect(find.text('Who'), findsOneWidget);
      expect(on('everyone'), isFalse);
      expect(on('ada'), isTrue);
      expect(on('sam'), isFalse);
      expect(on('lee'), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('one person or none leaves the row out', (tester) async {
      await pumpAt(tester, _Harness().editor(draft: forAda, people: ['ada']));
      expect(find.text('Who'), findsNothing);
      expect(find.byKey(const ValueKey('event_who_everyone')), findsNothing);
    });

    testWidgets('a person is added, and Everyone takes their place', (
      tester,
    ) async {
      final h = _Harness();
      await pumpAt(tester, h.editor(draft: forAda, people: household));
      await tester.tap(find.byKey(const ValueKey('event_who_sam')));
      expect(h.changed?.people, ['ada', 'sam']);
      expect(h.changed?.household, isFalse);

      await tester.tap(find.byKey(const ValueKey('event_who_everyone')));
      expect(h.changed?.household, isTrue);
      expect(h.changed?.people, isEmpty);
    });

    testWidgets('an event for everyone ticks Everyone alone', (tester) async {
      await pumpAt(
        tester,
        _Harness().editor(draft: forAda.forEveryone(), people: household),
      );
      expect(
        tester
            .widget<FilterChip>(
              find.byKey(const ValueKey('event_who_everyone')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<FilterChip>(find.byKey(const ValueKey('event_who_ada')))
            .selected,
        isFalse,
      );
    });

    testWidgets('pictures come from the avatar builder', (tester) async {
      await pumpAt(
        tester,
        CalendarEventEditor(
          draft: forAda,
          people: household,
          avatarBuilder: (context, name, size) =>
              SizedBox.square(key: ValueKey('picture_$name'), dimension: size),
          onChanged: (_) {},
          onCancel: () {},
        ),
      );
      expect(find.byKey(const ValueKey('picture_sam')), findsOneWidget);
      expect(find.byKey(const ValueKey('avatar_sam')), findsNothing);
    });

    testTextScales('a household of eight wraps rather than scrolls', (
      tester,
      size,
    ) async {
      const eight = [
        'ada',
        'sam',
        'lee',
        'grandma',
        'grandpa',
        'theodora',
        'maximilian',
        'jo',
      ];
      await pumpAt(
        tester,
        shown(_Harness().editor(draft: forAda, people: eight), size),
        size: size,
      );
      final everyone = tester.getTopLeft(
        find.byKey(const ValueKey('event_who_everyone')),
      );
      final last = tester.getTopLeft(
        find.byKey(const ValueKey('event_who_jo')),
      );
      expect(last.dy, greaterThan(everyone.dy));
      final right = tester.getTopRight(find.byType(CalendarEventEditor)).dx;
      for (final name in eight) {
        expect(
          tester.getTopRight(find.byKey(ValueKey('event_who_$name'))).dx,
          lessThanOrEqualTo(right),
          reason: name,
        );
      }
      await expectHoldsTogether(tester, size);
    });
  });

  // #4815: yearly, every-N, weekday and positional monthly repeats.
  group('repeat choices (#4815)', () {
    testBothViewports('offers all seven plain-English choices and no jargon', (
      tester,
      size,
    ) async {
      final h = _Harness();
      await pumpAt(tester, h.editor(), size: size);
      for (final label in [
        'Does not repeat',
        'Every day',
        'Every week',
        'Every 2 weeks',
        'Every month',
        'Every year',
        'Custom',
      ]) {
        expect(find.text(label), findsOneWidget);
      }

      // Tap Every 2 weeks.
      final biweekly = find.byKey(const ValueKey('event_repeat_biweekly'));
      await tester.ensureVisible(biweekly);
      await tester.tap(biweekly);
      expect(h.changed?.repeat, CalendarRepeat.weekly);
      expect(h.changed?.repeatInterval, 2);

      // Tap Every year.
      final yearly = find.byKey(const ValueKey('event_repeat_yearly'));
      await tester.ensureVisible(yearly);
      await tester.tap(yearly);
      expect(h.changed?.repeat, CalendarRepeat.yearly);
      expect(h.changed?.repeatInterval, 1);

      await pumpAt(
        tester,
        h.editor(
          draft: _draft.copyWith(
            start: DateTime(2026, 3, 4, 16),
            end: DateTime(2026, 3, 4, 17),
            repeat: CalendarRepeat.yearly,
          ),
        ),
        size: size,
      );
      expect(find.text('Every year on March 4.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('Custom opens one inline step for weekly and monthly', (
      tester,
      size,
    ) async {
      final h = _Harness();
      // Start on a Thursday (Sep 17, 2026 = third Thursday).
      await pumpAt(tester, h.editor(), size: size);

      final custom = find.byKey(const ValueKey('event_repeat_custom'));
      await tester.ensureVisible(custom);
      await tester.tap(custom);
      await tester.pump();
      expect(h.changed?.repeat, CalendarRepeat.weekly);

      await pumpAt(tester, h.editor(draft: h.changed), size: size);
      // Increment interval to 2.
      final more = find.byKey(const ValueKey('event_repeat_every_more'));
      await tester.ensureVisible(more);
      await tester.tap(more);
      expect(h.changed?.repeatInterval, 2);

      // Toggle Tuesday alongside Thursday.
      await pumpAt(tester, h.editor(draft: h.changed), size: size);
      final tue = find.byKey(const ValueKey('event_repeat_weekday_tue'));
      await tester.ensureVisible(tue);
      await tester.tap(tue);
      expect(h.changed?.repeatWeekdays, [DateTime.tuesday, DateTime.thursday]);

      await pumpAt(tester, h.editor(draft: h.changed), size: size);
      expect(
        find.text('Every 2 weeks on Tuesday and Thursday.'),
        findsOneWidget,
      );

      // Switch to months and pick positional weekday.
      final unitMonth = find.byKey(const ValueKey('event_repeat_unit_monthly'));
      await tester.ensureVisible(unitMonth);
      await tester.tap(unitMonth);
      expect(h.changed?.repeat, CalendarRepeat.monthly);

      await pumpAt(tester, h.editor(draft: h.changed), size: size);
      expect(find.text('on day 17'), findsOneWidget);
      expect(find.text('on the third Thursday'), findsOneWidget);
      final byWeekday = find.byKey(
        const ValueKey('event_repeat_monthly_weekday'),
      );
      await tester.ensureVisible(byWeekday);
      await tester.tap(byWeekday);
      expect(h.changed?.repeatMonthlyBy, CalendarMonthlyBy.weekday);

      await pumpAt(tester, h.editor(draft: h.changed), size: size);
      expect(
        find.text('Every 2 months on the third Thursday.'),
        findsOneWidget,
      );

      // Verify zero rule jargon in the visible UI.
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        final copy = (text.data ?? '').toLowerCase();
        expect(copy, isNot(contains('interval')));
        expect(copy, isNot(contains('rrule')));
        expect(copy, isNot(contains('byday')));
      }
      expect(tester.takeException(), isNull);
    });

    testBothViewports(
      'monthly last weekday appears when start is last in month',
      (tester, size) async {
        final lastFri = CalendarEventDraft(
          title: 'Retro',
          start: DateTime(2026, 11, 27, 17),
          end: DateTime(2026, 11, 27, 18),
          repeat: CalendarRepeat.monthly,
          repeatMonthlyBy: CalendarMonthlyBy.lastWeekday,
        );
        await pumpAt(tester, _Harness().editor(draft: lastFri), size: size);
        expect(find.text('on the last Friday'), findsOneWidget);
        expect(find.text('Every month on the last Friday.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports('unknown repeat cannot be edited or saved over', (
      tester,
      size,
    ) async {
      final unknown = _draft.copyWith(repeat: CalendarRepeat.unknown);
      final h = _Harness();
      await pumpAt(tester, h.editor(draft: unknown), size: size);
      expect(
        find.byKey(const ValueKey('event_repeat_unknown')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('event_repeat_none')), findsNothing);
      expect(find.text('Repeat ends'), findsNothing);
      final save = tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey('event_save')),
      );
      expect(save.onPressed, isNull);
      expect(tester.takeException(), isNull);
    });

    testTextScales('custom weekly repeat fits without horizontal scroll', (
      tester,
      size,
    ) async {
      final customWeekly = _draft.copyWith(
        repeat: CalendarRepeat.weekly,
        repeatInterval: 2,
        repeatWeekdays: const [DateTime.tuesday, DateTime.thursday],
        repeatUntil: DateTime(2026, 12, 31),
      );
      await pumpAt(
        tester,
        shown(_Harness().editor(draft: customWeekly), size),
        size: size,
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Scrollable &&
              w.axisDirection == AxisDirection.right &&
              w.restorationId != 'editable',
        ),
        findsNothing,
      );
      final right = tester.getTopRight(find.byType(CalendarEventEditor)).dx;
      for (final key in [
        'event_repeat_none',
        'event_repeat_daily',
        'event_repeat_weekly',
        'event_repeat_biweekly',
        'event_repeat_monthly',
        'event_repeat_yearly',
        'event_repeat_custom',
        'event_repeat_every_more',
        'event_repeat_unit_yearly',
        'event_repeat_weekday_sun',
      ]) {
        expect(
          tester.getTopRight(find.byKey(ValueKey(key))).dx,
          lessThanOrEqualTo(right),
          reason: key,
        );
      }
      await expectHoldsTogether(tester, size);
    });

    testTextScales('custom monthly repeat fits without horizontal scroll', (
      tester,
      size,
    ) async {
      final customMonthly = CalendarEventDraft(
        title: 'Team retro',
        start: DateTime(2026, 11, 27, 17),
        end: DateTime(2026, 11, 27, 18),
        repeat: CalendarRepeat.monthly,
        repeatInterval: 2,
        repeatMonthlyBy: CalendarMonthlyBy.lastWeekday,
      );
      await pumpAt(
        tester,
        shown(_Harness().editor(draft: customMonthly), size),
        size: size,
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Scrollable &&
              w.axisDirection == AxisDirection.right &&
              w.restorationId != 'editable',
        ),
        findsNothing,
      );
      final right = tester.getTopRight(find.byType(CalendarEventEditor)).dx;
      for (final key in [
        'event_repeat_monthly_date',
        'event_repeat_monthly_weekday',
        'event_repeat_monthly_last_weekday',
      ]) {
        expect(
          tester.getTopRight(find.byKey(ValueKey(key))).dx,
          lessThanOrEqualTo(right),
          reason: key,
        );
      }
      await expectHoldsTogether(tester, size);
    });
  });

  // #4820: birthdays and anniversaries short form.
  group('birthdays and anniversaries', () {
    testBothViewports(
      'new event offers Birthday and Anniversary beside Event',
      (tester, size) async {
        final h = _Harness();
        await pumpAt(
          tester,
          h.editor(isNew: true, withDelete: false),
          size: size,
        );
        expect(find.byKey(const ValueKey('event_kind_event')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('event_kind_birthday')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('event_kind_anniversary')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('event_kind_birthday')));
        expect(h.changed?.kind, CalendarEventKind.birthday);
        expect(h.changed?.allDay, isTrue);
        expect(h.changed?.repeat, CalendarRepeat.yearly);
        expect(
          h.changed?.reminderMinutes,
          CalendarReminders.defaultOccasionMinutes,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports(
      'short form shows only name, date, Year (optional) and reminder',
      (tester, size) async {
        final birthday = _draft
            .withKind(CalendarEventKind.birthday)
            .copyWith(title: 'Ada');
        final h = _Harness();
        await pumpAt(
          tester,
          h.editor(draft: birthday, isNew: true, withDelete: false),
          size: size,
        );
        expect(find.text('New birthday'), findsOneWidget);
        expect(find.text('Whose'), findsOneWidget);
        expect(find.text('Date'), findsOneWidget);
        expect(find.text('Year (optional)'), findsOneWidget);
        expect(find.text('Remind me'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('event_occasion_name')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('event_occasion_month')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('event_occasion_day')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('event_occasion_year')),
          findsOneWidget,
        );
        expect(find.text('On the day, 9 AM'), findsOneWidget);

        // No times, no place, no repeat, no notes, no all-day switch.
        expect(find.byKey(const ValueKey('event_all_day')), findsNothing);
        expect(find.byKey(const ValueKey('event_start_time')), findsNothing);
        expect(find.byKey(const ValueKey('event_end_time')), findsNothing);
        expect(find.byKey(const ValueKey('event_location')), findsNothing);
        expect(find.byKey(const ValueKey('event_notes')), findsNothing);
        expect(find.byKey(const ValueKey('event_repeat_none')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports('editing a saved birthday reopens the short form', (
      tester,
      size,
    ) async {
      final saved = CalendarEventDraft(
        title: 'Ada',
        start: DateTime(2018, 5, 10),
        end: DateTime(2018, 5, 11),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        reminderMinutes: CalendarReminders.defaultOccasionMinutes,
        kind: CalendarEventKind.birthday,
        occasionYear: '2018',
      );
      await pumpAt(
        tester,
        _Harness().editor(draft: saved, isNew: false, withDelete: true),
        size: size,
      );
      expect(find.text('Edit birthday'), findsOneWidget);
      expect(find.byKey(const ValueKey('event_kind_event')), findsNothing);
      expect(find.text('Ada'), findsOneWidget);
      expect(find.text('2018'), findsOneWidget);
      expect(find.byKey(const ValueKey('event_delete')), findsOneWidget);
      expect(find.byKey(const ValueKey('event_location')), findsNothing);
      expect(find.byKey(const ValueKey('event_repeat_none')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('shows yearError inline under Year (optional)', (
      tester,
      size,
    ) async {
      final bad = _draft
          .withKind(CalendarEventKind.birthday)
          .withOccasionMonthDay(2, 29)
          .withOccasionYear('2025');
      await pumpAt(
        tester,
        _Harness().editor(
          draft: bad,
          isNew: true,
          canSave: false,
          yearError: 'February 29 is only in leap years.',
        ),
        size: size,
      );
      expect(find.text('February 29 is only in leap years.'), findsOneWidget);
      expect(
        tester
            .widget<ButtonStyleButton>(find.byKey(const ValueKey('event_save')))
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    });

    testTextScales('birthday short form holds together', (tester, size) async {
      final birthday = _draft
          .withKind(CalendarEventKind.birthday)
          .copyWith(title: 'Ada')
          .withOccasionYear('2018');
      await pumpAt(
        tester,
        shown(
          _Harness().editor(draft: birthday, isNew: true, withDelete: false),
          size,
        ),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  });

  // #4840: "Only I can see this" switch, "Only you can see this" notice,
  // owner constraints, and other-people constraints.
  group('private events (#4840)', () {
    const household = ['ada', 'sam', 'lee'];
    final forAda = _draft.copyWith(people: ['ada']);

    testBothViewports(
      'new event toggles Only I can see this on and locks Who',
      (tester, size) async {
        final h = _Harness();
        await pumpAt(
          tester,
          h.editor(draft: forAda, isNew: true, people: household, me: 'ada'),
          size: size,
        );
        expect(find.text('Only I can see this'), findsOneWidget);
        final toggle = find.byKey(const ValueKey('event_private'));
        expect(tester.widget<Switch>(toggle).value, isFalse);
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        expect(h.changed?.isPrivate, isTrue);

        await pumpAt(
          tester,
          h.editor(
            draft: forAda.copyWith(isPrivate: true),
            isNew: true,
            people: household,
            me: 'ada',
          ),
          size: size,
        );
        expect(find.text('Only you can see this.'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('event_who_private_note')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<FilterChip>(
                find.byKey(const ValueKey('event_who_everyone')),
              )
              .onSelected,
          isNull,
        );
        expect(
          tester
              .widget<FilterChip>(find.byKey(const ValueKey('event_who_sam')))
              .onSelected,
          isNull,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports(
      'editing a private event shows Only you can see this and can turn it off',
      (tester, size) async {
        final h = _Harness();
        await pumpAt(
          tester,
          h.editor(
            draft: forAda.copyWith(isPrivate: true),
            isNew: false,
            people: household,
            me: 'ada',
            isOwner: true,
            hasOwner: true,
          ),
          size: size,
        );
        expect(
          find.byKey(const ValueKey('event_private_notice')),
          findsOneWidget,
        );
        expect(find.text('Only you can see this'), findsOneWidget);
        final toggle = find.byKey(const ValueKey('event_private'));
        expect(tester.widget<Switch>(toggle).value, isTrue);
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        expect(h.changed?.isPrivate, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'disables privacy switch when naming other people or Everyone',
      (tester) async {
        for (final draft in [
          _draft.copyWith(people: ['ada', 'sam']),
          _draft.forEveryone(),
        ]) {
          await pumpAt(
            tester,
            _Harness().editor(
              draft: draft,
              isNew: true,
              people: household,
              me: 'ada',
            ),
          );
          final toggle = tester.widget<Switch>(
            find.byKey(const ValueKey('event_private')),
          );
          expect(toggle.onChanged, isNull);
          expect(
            find.text('Remove other people to make this event private.'),
            findsOneWidget,
          );
        }
      },
    );

    testWidgets('disables privacy switch for an event with no owner', (
      tester,
    ) async {
      await pumpAt(
        tester,
        _Harness().editor(
          draft: _draft,
          isNew: false,
          isOwner: false,
          hasOwner: false,
          people: household,
          me: 'ada',
        ),
      );
      final toggle = tester.widget<Switch>(
        find.byKey(const ValueKey('event_private')),
      );
      expect(toggle.onChanged, isNull);
      expect(
        find.text("Events with no owner can't be private."),
        findsOneWidget,
      );
    });

    testWidgets('hides privacy switch when editing another account event', (
      tester,
    ) async {
      await pumpAt(
        tester,
        _Harness().editor(
          draft: _draft,
          isNew: false,
          isOwner: false,
          hasOwner: true,
          people: household,
          me: 'ada',
        ),
      );
      expect(find.byKey(const ValueKey('event_private')), findsNothing);
      expect(find.text('Only I can see this'), findsNothing);
    });
  });
}
