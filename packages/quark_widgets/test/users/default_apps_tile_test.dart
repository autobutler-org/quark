import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Quark's default apps row on the People tab (#5132).
void main() {
  for (final (name, apps, summary) in [
    ('every app', GrantableApp.all, 'Every app'),
    ('no app', const <GrantableApp>{}, 'No apps'),
    ('some apps', const {GrantableApp.chat, GrantableApp.files}, 'Files, Chat'),
  ]) {
    testBothViewports('names $name', (tester, size) async {
      await pumpAt(tester, DefaultAppsTile(apps: apps), size: size);

      expect(find.text('Default apps'), findsOneWidget);
      expect(find.textContaining(summary, findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('reports a tap', (tester) async {
    var edits = 0;
    await pumpAt(
      tester,
      DefaultAppsTile(apps: GrantableApp.all, onEdit: () => edits++),
    );

    await tester.tap(find.byKey(const ValueKey('default_apps_tile')));
    await tester.pump();

    expect(edits, 1);
  });
}
