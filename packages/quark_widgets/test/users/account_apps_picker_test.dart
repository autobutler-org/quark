import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The nine-app switch picker shared by Add user, Approve request, and Edit
/// apps (#4118).
void main() {
  testBothViewports('renders all nine apps, explanation, and toggles sets', (
    tester,
    size,
  ) async {
    var selected = GrantableApp.all;
    final changes = <Set<GrantableApp>>[];

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: StatefulBuilder(
          builder: (context, setState) => AccountAppsPicker(
            selected: selected,
            onChanged: (next) {
              changes.add(next);
              setState(() => selected = next);
            },
          ),
        ),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('account_apps_explanation')),
      findsOneWidget,
    );
    expect(find.text(AccountAppsPicker.explanation), findsOneWidget);

    for (final app in GrantableApp.values) {
      final tile = find.byKey(ValueKey('account_apps_${app.id}'));
      expect(tile, findsOneWidget);
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    }

    final chatTile = find.byKey(const ValueKey('account_apps_chat'));
    await tester.ensureVisible(chatTile);
    await tester.tap(chatTile);
    await tester.pump();

    expect(changes.last, GrantableApp.all.difference({GrantableApp.chat}));
    expect(tester.widget<SwitchListTile>(chatTile).value, isFalse);

    await tester.tap(chatTile);
    await tester.pump();

    expect(changes.last, GrantableApp.all);
    expect(tester.widget<SwitchListTile>(chatTile).value, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('allows turning every app off', (tester) async {
    var selected = GrantableApp.all;

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: StatefulBuilder(
          builder: (context, setState) => AccountAppsPicker(
            selected: selected,
            onChanged: (next) => setState(() => selected = next),
          ),
        ),
      ),
    );

    for (final app in GrantableApp.values) {
      final tile = find.byKey(ValueKey('account_apps_${app.id}'));
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pump();
    }

    expect(selected, isEmpty);
  });

  testWidgets('disables every switch when onChanged is null', (tester) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(
        child: AccountAppsPicker(selected: {GrantableApp.files}),
      ),
    );

    for (final app in GrantableApp.values) {
      final tile = tester.widget<SwitchListTile>(
        find.byKey(ValueKey('account_apps_${app.id}')),
      );
      expect(tile.onChanged, isNull);
    }
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: explanation uses mutedForeground token', (
      tester,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: AccountAppsPicker(
            selected: GrantableApp.all,
            onChanged: (_) {},
          ),
        ),
        brightness: brightness,
      );

      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('account_apps_explanation')),
            )
            .style
            ?.color,
        tokens.mutedForeground,
      );
    });
  }
}
