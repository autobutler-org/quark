/// Tests `QuarkChatScheduleSheet` (#5499, #5500): household presets before and
/// after 20:00, custom date/time selection, past-time rejection, dark/light
/// tokens, large text scaling, and 48dp accessibility tap targets.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  final afternoonNow = DateTime(2026, 12, 25, 14, 15);
  final lateNightNow = DateTime(2026, 12, 25, 21, 30);

  testBothViewports(
    'renders Deliver later presets before 20:00 and fires onSelect once',
    (tester, size) async {
      final chosen = <DateTime>[];
      final presets = QuarkChatScheduleSheet.deliverLaterPresets(afternoonNow);
      await pumpInSheet(
        tester,
        QuarkChatScheduleSheet(
          now: () => afternoonNow,
          subtitle:
              'Stays on this device until it sends. Your Quark never sees it early.',
          presets: presets,
          onSelect: chosen.add,
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('chat_schedule_subtitle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_schedule_preset_in_1_hour')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_schedule_preset_tonight')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_schedule_preset_tomorrow_morning')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_schedule_custom_toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('chat_schedule_error')), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('chat_schedule_preset_tonight')),
      );
      await tester.pump();

      expect(chosen, [DateTime(2026, 12, 25, 20)]);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('omits Tonight at 20:00 once 20:00 has already passed', (
    tester,
  ) async {
    final deliverPresets = QuarkChatScheduleSheet.deliverLaterPresets(
      lateNightNow,
    );
    expect(deliverPresets.map((p) => p.id), ['in_1_hour', 'tomorrow_morning']);

    final remindPresets = QuarkChatScheduleSheet.reminderPresets(lateNightNow);
    expect(remindPresets.map((p) => p.id), [
      'in_30_minutes',
      'in_2_hours',
      'tomorrow_morning',
    ]);

    await pumpInSheet(
      tester,
      QuarkChatScheduleSheet(
        now: () => lateNightNow,
        presets: deliverPresets,
        onSelect: (_) {},
      ),
    );
    expect(
      find.byKey(const ValueKey('chat_schedule_preset_tonight')),
      findsNothing,
    );
  });

  testBothViewports(
    'expands Pick date and time…, rejects past times, and confirms future time',
    (tester, size) async {
      final chosen = <DateTime>[];
      DateTime? nextPickedDate = DateTime(2026, 12, 25);
      TimeOfDay? nextPickedTime = const TimeOfDay(hour: 13, minute: 0);

      await pumpInSheet(
        tester,
        QuarkChatScheduleSheet(
          now: () => afternoonNow,
          presets: QuarkChatScheduleSheet.deliverLaterPresets(afternoonNow),
          confirmLabel: 'Schedule',
          pickDate: (_, _) async => nextPickedDate,
          pickTime: (_, _) async => nextPickedTime,
          onSelect: chosen.add,
        ),
        size: size,
      );

      await tester.tap(
        find.byKey(const ValueKey('chat_schedule_custom_toggle')),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('chat_schedule_custom_date')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_schedule_custom_time')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_schedule_custom_submit')),
        findsOneWidget,
      );

      // Pick a time earlier today (13:00 when now is 14:15) -> rejected cleanly.
      await tester.tap(find.byKey(const ValueKey('chat_schedule_custom_time')));
      await tester.pump();

      expect(find.byKey(const ValueKey('chat_schedule_error')), findsOneWidget);
      expect(find.text(QuarkChatScheduleSheet.pastTimeError), findsOneWidget);
      final disabledSubmit = tester.widget<FilledButton>(
        find.byKey(const ValueKey('chat_schedule_custom_submit')),
      );
      expect(disabledSubmit.onPressed, isNull);
      expect(chosen, isEmpty);

      // Pick tomorrow at 09:45 -> error clears and Schedule submits once.
      nextPickedDate = DateTime(2026, 12, 26);
      nextPickedTime = const TimeOfDay(hour: 9, minute: 45);
      await tester.tap(find.byKey(const ValueKey('chat_schedule_custom_date')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('chat_schedule_custom_time')));
      await tester.pump();

      expect(find.byKey(const ValueKey('chat_schedule_error')), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('chat_schedule_custom_submit')),
      );
      await tester.pump();

      expect(chosen, [DateTime(2026, 12, 26, 9, 45)]);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('rejects a preset that slipped into the past while open', (
    tester,
  ) async {
    var currentNow = afternoonNow;
    final chosen = <DateTime>[];
    final presets = QuarkChatScheduleSheet.deliverLaterPresets(afternoonNow);
    await pumpInSheet(
      tester,
      QuarkChatScheduleSheet(
        now: () => currentNow,
        presets: presets,
        onSelect: chosen.add,
      ),
    );

    // Advance clock past Tonight 20:00 while sheet sits open.
    currentNow = DateTime(2026, 12, 25, 20, 5);
    await tester.tap(
      find.byKey(const ValueKey('chat_schedule_preset_tonight')),
    );
    await tester.pump();

    expect(chosen, isEmpty);
    expect(find.byKey(const ValueKey('chat_schedule_error')), findsOneWidget);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from QuarkTokens', (tester) async {
      await pumpInSheet(
        tester,
        QuarkChatScheduleSheet(
          now: () => afternoonNow,
          subtitle: 'Stays on this device.',
          presets: QuarkChatScheduleSheet.reminderPresets(afternoonNow),
          onSelect: (_) {},
        ),
        brightness: brightness,
      );

      expect(tester.takeException(), isNull);
      final subtitle = tester.widget<Text>(
        find.byKey(const ValueKey('chat_schedule_subtitle')),
      );
      expect(subtitle.style?.color, tokens.mutedForeground);
    });
  }

  testTextScales('holds together with custom picker expanded', (
    tester,
    size,
  ) async {
    await pumpInSheet(
      tester,
      QuarkChatScheduleSheet(
        now: () => afternoonNow,
        subtitle:
            'Stays on this device until it sends. Your Quark never sees it early.',
        presets: QuarkChatScheduleSheet.deliverLaterPresets(afternoonNow),
        onSelect: (_) {},
      ),
      size: size,
    );
    await tester.tap(find.byKey(const ValueKey('chat_schedule_custom_toggle')));
    await tester.pump();
    await expectHoldsTogether(tester, size);
  });
}
