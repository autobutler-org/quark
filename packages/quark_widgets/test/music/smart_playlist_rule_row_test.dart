import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Smart playlist rule row: text, numeric range, rating, loved, and removal.
void main() {
  testBothViewports('edits values and reports removal on narrow and wide', (
    tester,
    size,
  ) async {
    SmartPlaylistRuleDraft? latest;
    var removed = 0;

    await pumpAt(
      tester,
      SmartPlaylistRuleRow(
        index: 0,
        rule: const SmartPlaylistRuleDraft(
          field: SmartPlaylistField.year,
          op: SmartPlaylistOperator.between,
          value: '1960',
          secondValue: '1975',
        ),
        onChanged: (next) => latest = next,
        onRemove: () => removed++,
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('smart_playlist_rule_0')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('smart_playlist_rule_value_0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('smart_playlist_rule_value2_0')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('smart_playlist_rule_value_0')),
      '1958',
    );
    expect(latest?.value, '1958');

    await tester.tap(
      find.byKey(const ValueKey('smart_playlist_rule_remove_0')),
    );
    await tester.pump();
    expect(removed, 1);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('renders rating and loved selectors without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SmartPlaylistRuleRow(
            index: 0,
            rule: const SmartPlaylistRuleDraft(
              field: SmartPlaylistField.rating,
              op: SmartPlaylistOperator.gte,
              value: '4',
            ),
            onChanged: (_) {},
          ),
          SmartPlaylistRuleRow(
            index: 1,
            rule: const SmartPlaylistRuleDraft(
              field: SmartPlaylistField.loved,
              op: SmartPlaylistOperator.isEqual,
              value: 'true',
            ),
            onChanged: (_) {},
          ),
        ],
      ),
      size: size,
    );

    expect(find.text('4 stars'), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
