import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers [QuarkAutoUpdateSettingsCard]: available and unavailable states,
/// switch and quiet-time callbacks, saving/error states, dark/light tokens,
/// narrow/wide viewports, and large text.
void main() {
  const options = [
    QuarkQuietHourOption(hour: 0, label: '12:00 AM (Midnight)'),
    QuarkQuietHourOption(hour: 3, label: '3:00 AM (Recommended)'),
    QuarkQuietHourOption(hour: 22, label: '10:00 PM'),
  ];

  testWidgets('renders unavailable notice without switch or picker', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkAutoUpdateSettingsCard(
        isAvailable: false,
        enabled: false,
        quietHour: 3,
        scheduleSummary: '',
        quietHourOptions: options,
        unavailableMessage:
            'Automatic updates are handled outside the app on this device.',
      ),
    );

    expect(
      find.byKey(const ValueKey('updates_unavailable_notice')),
      findsOneWidget,
    );
    expect(
      find.text(
        'Automatic updates are handled outside the app on this device.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('updates_auto_switch')), findsNothing);
    expect(
      find.byKey(const ValueKey('updates_quiet_hour_picker')),
      findsNothing,
    );
  });

  testWidgets('toggles automatic updates and picks a quiet hour', (
    tester,
  ) async {
    final enabledChanges = <bool>[];
    final hourChanges = <int>[];

    await pumpAt(
      tester,
      QuarkAutoUpdateSettingsCard(
        isAvailable: true,
        enabled: true,
        quietHour: 3,
        scheduleSummary: 'Quark will install updates overnight around 3:00 AM.',
        quietHourOptions: options,
        onEnabledChanged: enabledChanges.add,
        onQuietHourChanged: hourChanges.add,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('updates_auto_switch')));
    await tester.pump();
    expect(enabledChanges, [false]);

    await tester.tap(find.byKey(const ValueKey('updates_quiet_hour_picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10:00 PM').last);
    await tester.pumpAndSettle();
    expect(hourChanges, [22]);
  });

  testWidgets('offers the admin their own time zone', (tester) async {
    var used = 0;
    Widget card({bool isSaving = false}) => QuarkAutoUpdateSettingsCard(
      isAvailable: true,
      enabled: true,
      quietHour: 3,
      scheduleSummary: 'Quark will install updates around 3:00 AM UTC.',
      quietHourOptions: options,
      isSaving: isSaving,
      timeZoneNote: 'This hour is in UTC, not your own time.',
      onUseLocalTime: () => used++,
    );
    final button = find.byKey(const ValueKey('updates_use_local_time'));

    await pumpAt(tester, card());
    expect(
      find.byKey(const ValueKey('updates_time_zone_note')),
      findsOneWidget,
    );
    await tester.tap(button);
    expect(used, 1);

    await pumpAt(tester, card(isSaving: true));
    expect(tester.widget<TextButton>(button).onPressed, isNull);
  });

  testWidgets('disables controls while saving and renders caller error', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkAutoUpdateSettingsCard(
        isAvailable: true,
        enabled: true,
        quietHour: 3,
        scheduleSummary: 'Quark will install updates overnight.',
        quietHourOptions: options,
        isSaving: true,
        error: "Couldn't save your update settings.",
        onEnabledChanged: (_) {},
        onQuietHourChanged: (_) {},
      ),
    );

    expect(
      find.byKey(const ValueKey('updates_settings_saving')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('updates_settings_error')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<SettingsRow>(
            find.byKey(const ValueKey('updates_auto_switch')),
          )
          .onChanged,
      isNull,
    );
    expect(
      tester
          .widget<QuarkDropdownField<int>>(
            find.byKey(const ValueKey('updates_quiet_hour_picker')),
          )
          .onChanged,
      isNull,
    );
  });

  testWidgets('disables quiet-time picker when automatic updates are off', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkAutoUpdateSettingsCard(
        isAvailable: true,
        enabled: false,
        quietHour: 3,
        scheduleSummary:
            'Turn this on so Quark keeps itself up to date while you sleep.',
        quietHourOptions: options,
        onEnabledChanged: (_) {},
        onQuietHourChanged: (_) {},
      ),
    );

    expect(
      tester
          .widget<QuarkDropdownField<int>>(
            find.byKey(const ValueKey('updates_quiet_hour_picker')),
          )
          .onChanged,
      isNull,
    );
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: error color comes from tokens', (tester) async {
      await pumpAt(
        tester,
        const QuarkAutoUpdateSettingsCard(
          isAvailable: true,
          enabled: true,
          quietHour: 3,
          scheduleSummary: 'Quark will install updates overnight.',
          quietHourOptions: options,
          error: "Couldn't save the quiet time.",
        ),
        brightness: brightness,
      );

      final errorText = tester.widget<Text>(
        find.byKey(const ValueKey('updates_settings_error')),
      );
      expect(errorText.style?.color, tokens.error);
      expect(tester.takeException(), isNull);
    });
  }

  testBothViewports('lays out cleanly at both viewports', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkAutoUpdateSettingsCard(
          isAvailable: true,
          enabled: true,
          quietHour: 3,
          scheduleSummary:
              'Quark will install updates overnight around 3:00 AM, only when '
              'nobody is uploading or backing up.',
          quietHourOptions: options,
          onEnabledChanged: (_) {},
          onQuietHourChanged: (_) {},
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  testLargeText('survives large text', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkAutoUpdateSettingsCard(
          isAvailable: true,
          enabled: true,
          quietHour: 3,
          scheduleSummary:
              'Quark will install updates overnight around 3:00 AM.',
          quietHourOptions: options,
          onEnabledChanged: (_) {},
          onQuietHourChanged: (_) {},
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
