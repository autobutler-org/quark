// The summary card at the top of Settings: signed-in person and Quark health.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders signed-in person and Quark health line', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkSettingsSummaryCard(
        username: 'ada',
        subtitle: 'Admin · Home',
        healthLabel: 'Your Quark is working well',
        healthTone: SettingsHealthTone.good,
        onTapProfile: () {},
        onTapHealth: () {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('settings_summary_card')), findsOne);
    expect(find.text('ada'), findsOne);
    expect(find.text('Admin · Home'), findsOne);
    expect(find.text('Your Quark is working well'), findsOne);
  });

  testLargeText('survives 200% text in both viewports', (tester, size) async {
    await pumpAt(
      tester,
      QuarkSettingsSummaryCard(
        username: 'ada',
        subtitle: 'Admin · Home',
        healthLabel: 'Your Quark is working well',
        healthTone: SettingsHealthTone.good,
        onTapProfile: () {},
        onTapHealth: () {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping profile and health rows invokes their callbacks', (
    tester,
  ) async {
    var profileTaps = 0;
    var healthTaps = 0;
    await pumpAt(
      tester,
      QuarkSettingsSummaryCard(
        username: 'ada',
        healthLabel: '1 health alert',
        healthTone: SettingsHealthTone.warning,
        onTapProfile: () => profileTaps++,
        onTapHealth: () => healthTaps++,
      ),
      size: narrowViewport,
    );

    await tester.tap(find.byKey(const ValueKey('settings_summary_profile')));
    await tester.tap(find.byKey(const ValueKey('settings_summary_health')));

    expect(profileTaps, 1);
    expect(healthTaps, 1);
  });

  testWidgets('supports every health tone and a custom avatar', (tester) async {
    for (final tone in SettingsHealthTone.values) {
      await pumpAt(
        tester,
        QuarkSettingsSummaryCard(
          username: 'ada',
          avatar: const SizedBox(
            key: ValueKey('custom_avatar'),
            width: 40,
            height: 40,
          ),
          healthLabel: 'Status ${tone.name}',
          healthTone: tone,
        ),
        size: narrowViewport,
      );

      expect(find.byKey(const ValueKey('custom_avatar')), findsOne);
      expect(find.text('Status ${tone.name}'), findsOne);
      expect(tester.takeException(), isNull);
    }
  });
}
