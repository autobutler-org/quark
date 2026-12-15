import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _key = ValueKey('settings_row');

/// One flat row of a settings screen: a tap row or a switch row sized for
/// hairline-separated sections (#4104, #4096).
void main() {
  testBothViewports(
    'tap row: shows its parts without a card and reports a tap',
    (tester, size) async {
      var taps = 0;
      await pumpAt(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: SettingsRow(
            key: _key,
            leading: const Icon(QuarkIcons.storage),
            title: const Text('Storage devices'),
            subtitle: Text('View, mount and rename drives ' * 10),
            chevron: true,
            onTap: () => taps++,
          ),
        ),
        size: size,
      );

      expect(find.text('Storage devices'), findsOneWidget);
      expect(find.byIcon(QuarkIcons.storage), findsOneWidget);
      expect(find.byIcon(QuarkIcons.chevron_right), findsOneWidget);
      expect(find.byType(Card), findsNothing);
      expect(
        tester.widget<ListTile>(find.byType(ListTile)).contentPadding,
        EdgeInsets.zero,
      );

      await tester.tap(find.byKey(_key));
      expect(taps, 1);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('no chevron unless asked', (tester) async {
    await pumpAt(tester, const SettingsRow(title: Text('Sign out')));
    expect(find.byIcon(QuarkIcons.chevron_right), findsNothing);
  });

  testWidgets('destructive: icon and title in the error color, subtitle not', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const SettingsRow(
        leading: Icon(QuarkIcons.restart),
        title: Text('Reset this Quark'),
        subtitle: Text('Erases every account'),
        destructive: true,
      ),
    );
    final error = Theme.of(
      tester.element(find.byType(SettingsRow)),
    ).colorScheme.error;

    expect(
      IconTheme.of(tester.element(find.byIcon(QuarkIcons.restart))).color,
      error,
    );
    expect(
      DefaultTextStyle.of(
        tester.element(find.text('Reset this Quark')),
      ).style.color,
      error,
    );
    expect(
      DefaultTextStyle.of(
        tester.element(find.text('Erases every account')),
      ).style.color,
      isNot(error),
    );
  });

  for (final (state, value) in [('on', true), ('off', false)]) {
    testBothViewports('switch row $state: reports the flipped value', (
      tester,
      size,
    ) async {
      final changes = <bool>[];
      await pumpAt(
        tester,
        SettingsRow.toggle(
          key: _key,
          title: const Text('Demo mode'),
          subtitle: const Text('Shows bundled sample photos'),
          value: value,
          onChanged: changes.add,
        ),
        size: size,
      );

      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        value,
      );
      await tester.tap(find.byKey(_key));
      expect(changes, [!value]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('switch row without a callback is disabled', (tester) async {
    await pumpAt(
      tester,
      const SettingsRow.toggle(title: Text('Demo mode'), value: true),
    );
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
      isNull,
    );
  });

  testBothViewports(
    'hairline-separated section uses cozy height with 48dp hit targets',
    (tester, size) async {
      await pumpAt(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SettingsRow(
                key: const ValueKey('row_1'),
                title: const Text('One line'),
                onTap: () {},
              ),
              const Divider(height: 1),
              SettingsRow(
                key: const ValueKey('row_2'),
                title: const Text('Two lines'),
                subtitle: const Text('Short muted detail'),
                chevron: true,
                onTap: () {},
              ),
              const Divider(height: 1),
              SettingsRow.toggle(
                key: const ValueKey('row_3'),
                title: const Text('Toggle row'),
                value: true,
                onChanged: (_) {},
              ),
            ],
          ),
        ),
        size: size,
      );

      expect(find.byType(Card), findsNothing);
      expect(find.byType(Divider), findsNWidgets(2));
      expect(
        tester.getSize(find.byKey(const ValueKey('row_1'))).height,
        kMinInteractiveDimension,
      );
      final twoLineHeight = tester
          .getSize(find.byKey(const ValueKey('row_2')))
          .height;
      expect(twoLineHeight, greaterThanOrEqualTo(kMinInteractiveDimension));
      expect(twoLineHeight, lessThan(60));
      await expectTapTargetGuidelines(tester);
    },
  );
}
