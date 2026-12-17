import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Which occurrences of a repeating event a move, edit, or delete applies to
/// (#3215, #4818).
void main() {
  for (final (action, heading, body, prefix) in [
    (
      CalendarSeriesAction.move,
      'Move Soccer practice?',
      'This event repeats. Choose which ones move.',
      'calendar_move',
    ),
    (
      CalendarSeriesAction.edit,
      'Edit Soccer practice?',
      'This event repeats. Choose which ones change.',
      'calendar_edit',
    ),
    (
      CalendarSeriesAction.delete,
      'Delete Soccer practice?',
      'This event repeats. Choose which ones to delete.',
      'calendar_delete',
    ),
  ]) {
    testBothViewports('${action.name}: names the event and fires every key', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        CalendarSeriesScopeDialog(
          title: 'Soccer practice',
          action: action,
          onThisEvent: () => events.add('one'),
          onThisAndFollowing: () => events.add('following'),
          onAllEvents: () => events.add('all'),
          onCancel: () => events.add('cancel'),
        ),
        size: size,
      );
      expect(find.text(heading), findsOneWidget);
      expect(find.text(body), findsOneWidget);

      final thisTop = tester
          .getTopLeft(find.byKey(ValueKey('${prefix}_this')))
          .dy;
      final followingTop = tester
          .getTopLeft(find.byKey(ValueKey('${prefix}_following')))
          .dy;
      final allTop = tester
          .getTopLeft(find.byKey(ValueKey('${prefix}_all')))
          .dy;
      final cancelTop = tester
          .getTopLeft(find.byKey(ValueKey('${prefix}_cancel')))
          .dy;
      expect(thisTop, lessThan(followingTop));
      expect(followingTop, lessThan(allTop));
      expect(allTop, lessThan(cancelTop));

      await tester.tap(find.byKey(ValueKey('${prefix}_cancel')));
      await tester.tap(find.byKey(ValueKey('${prefix}_this')));
      await tester.tap(find.byKey(ValueKey('${prefix}_following')));
      await tester.tap(find.byKey(ValueKey('${prefix}_all')));
      await tester.pump();
      expect(events, ['cancel', 'one', 'following', 'all']);
      expect(tester.takeException(), isNull);
    });
  }

  testBothViewports(
    'omits "This event" when onThisEvent is null (repeat rule changed)',
    (tester, size) async {
      final events = <String>[];
      await pumpAt(
        tester,
        CalendarSeriesScopeDialog(
          title: 'Soccer practice',
          action: CalendarSeriesAction.edit,
          initialFocus: CalendarSeriesScope.one,
          onThisAndFollowing: () => events.add('following'),
          onAllEvents: () => events.add('all'),
          onCancel: () => events.add('cancel'),
        ),
        size: size,
      );
      expect(find.byKey(const ValueKey('calendar_edit_this')), findsNothing);
      expect(find.text('This event'), findsNothing);
      expect(
        find.byKey(const ValueKey('calendar_edit_following')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('calendar_edit_all')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar_edit_cancel')),
        findsOneWidget,
      );

      // Falls back to "This and following" when initialFocus was one.
      final followingButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('calendar_edit_following')),
      );
      expect(followingButton.autofocus, isTrue);

      await tester.tap(find.byKey(const ValueKey('calendar_edit_following')));
      await tester.tap(find.byKey(const ValueKey('calendar_edit_all')));
      await tester.tap(find.byKey(const ValueKey('calendar_edit_cancel')));
      await tester.pump();
      expect(events, ['following', 'all', 'cancel']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('keyboard starts on "This and following" by default', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      CalendarSeriesScopeDialog(
        title: 'Soccer practice',
        action: CalendarSeriesAction.edit,
        onThisEvent: () => events.add('one'),
        onThisAndFollowing: () => events.add('following'),
        onAllEvents: () => events.add('all'),
        onCancel: () => events.add('cancel'),
      ),
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('calendar_edit_this')),
          )
          .autofocus,
      isFalse,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('calendar_edit_following')),
          )
          .autofocus,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(events, ['following']);
  });

  testWidgets('keyboard starts on "This event" when initialFocus is one', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      CalendarSeriesScopeDialog(
        title: 'Soccer practice',
        action: CalendarSeriesAction.edit,
        initialFocus: CalendarSeriesScope.one,
        onThisEvent: () => events.add('one'),
        onThisAndFollowing: () => events.add('following'),
        onAllEvents: () => events.add('all'),
        onCancel: () => events.add('cancel'),
      ),
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('calendar_edit_this')),
          )
          .autofocus,
      isTrue,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('calendar_edit_following')),
          )
          .autofocus,
      isFalse,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(events, ['one']);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: delete buttons wear the error token', (tester) async {
      await pumpAt(
        tester,
        CalendarSeriesScopeDialog(
          title: 'Soccer practice',
          action: CalendarSeriesAction.delete,
          onThisEvent: () {},
          onThisAndFollowing: () {},
          onAllEvents: () {},
          onCancel: () {},
        ),
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      for (final suffix in ['this', 'following', 'all']) {
        final button = tester.widget<FilledButton>(
          find.byKey(ValueKey('calendar_delete_$suffix')),
        );
        expect(button.style?.backgroundColor?.resolve({}), tokens.error);
        expect(
          button.style?.foregroundColor?.resolve({}),
          tokens.errorForeground,
        );
      }
    });
  }

  testBothViewports('asks plainly about an untitled event, at large text', (
    tester,
    size,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final (action, heading) in [
      (CalendarSeriesAction.move, 'Move this repeating event?'),
      (CalendarSeriesAction.edit, 'Edit this repeating event?'),
      (CalendarSeriesAction.delete, 'Delete this repeating event?'),
    ]) {
      await pumpAt(
        tester,
        CalendarSeriesScopeDialog(
          title: '   ',
          action: action,
          onThisEvent: () {},
          onThisAndFollowing: () {},
          onAllEvents: () {},
          onCancel: () {},
        ),
        size: size,
      );
      expect(find.text(heading), findsOneWidget);
      expect(find.text('This and following'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testTextScales('holds together', (tester, size) async {
    await pumpAt(
      tester,
      CalendarSeriesScopeDialog(
        title:
            'Parent–teacher conference with Ms. Abernathy-Richardson about the field trip',
        action: CalendarSeriesAction.edit,
        onThisEvent: () {},
        onThisAndFollowing: () {},
        onAllEvents: () {},
        onCancel: () {},
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
