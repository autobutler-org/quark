import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Picker for which granted app an account opens on by default (#4120).
void main() {
  testBothViewports(
    'lists Automatic plus only availableApps and picks cleanly',
    (tester, size) async {
      final picked = <GrantableApp?>[];
      await pumpAt(
        tester,
        LandingAppPicker(
          fieldKey: const ValueKey('landing_picker'),
          availableApps: const {GrantableApp.photos, GrantableApp.chat},
          selected: null,
          helperText: 'Automatic opens Photos.',
          onChanged: picked.add,
        ),
        size: size,
      );

      expect(find.text('Automatic'), findsOneWidget);
      expect(find.text('Automatic opens Photos.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('landing_picker')));
      await tester.pumpAndSettle();

      expect(find.text('Files'), findsNothing);
      expect(find.text('Photos'), findsOneWidget);
      expect(find.text('Chat'), findsOneWidget);

      await tester.tap(find.text('Chat').last);
      await tester.pumpAndSettle();

      expect(picked, [GrantableApp.chat]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('choosing Automatic calls onChanged with null', (tester) async {
    GrantableApp? current = GrantableApp.chat;
    final picked = <GrantableApp?>[];

    await pumpAt(
      tester,
      StatefulBuilder(
        builder: (context, setState) => LandingAppPicker(
          fieldKey: const ValueKey('landing_picker'),
          availableApps: const {GrantableApp.files, GrantableApp.chat},
          selected: current,
          onChanged: (next) {
            picked.add(next);
            setState(() => current = next);
          },
        ),
      ),
    );

    expect(find.text('Chat'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('landing_picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Automatic').last);
    await tester.pumpAndSettle();

    expect(picked, [null]);
    expect(find.text('Automatic'), findsOneWidget);
  });

  testWidgets(
    'showUnavailableSelection renders revoked choice safely and lets user switch to Automatic',
    (tester) async {
      GrantableApp? current = GrantableApp.photos;
      final picked = <GrantableApp?>[];

      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => LandingAppPicker(
            fieldKey: const ValueKey('landing_picker'),
            availableApps: const {GrantableApp.files},
            selected: current,
            showUnavailableSelection: true,
            onChanged: (next) {
              picked.add(next);
              setState(() => current = next);
            },
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Photos (not available)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('landing_picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Automatic').last);
      await tester.pumpAndSettle();

      expect(picked, [null]);
      expect(find.text('Automatic'), findsOneWidget);
    },
  );

  testWidgets(
    'disables dropdown when availableApps is empty or onChanged is null',
    (tester) async {
      await pumpAt(
        tester,
        LandingAppPicker(
          fieldKey: const ValueKey('empty_picker'),
          availableApps: const {},
          selected: null,
          onChanged: (_) =>
              fail('should stay disabled when no apps are granted'),
        ),
      );

      final emptyField = tester.widget<QuarkDropdownField<String>>(
        find.byKey(const ValueKey('empty_picker')),
      );
      expect(emptyField.onChanged, isNull);

      await pumpAt(
        tester,
        const LandingAppPicker(
          fieldKey: ValueKey('disabled_picker'),
          availableApps: {GrantableApp.files},
          selected: GrantableApp.files,
          onChanged: null,
        ),
      );

      final disabledField = tester.widget<QuarkDropdownField<String>>(
        find.byKey(const ValueKey('disabled_picker')),
      );
      expect(disabledField.onChanged, isNull);
    },
  );
}
