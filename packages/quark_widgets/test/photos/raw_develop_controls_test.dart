import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'shows three plain sliders, Auto, and note without overflow',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: RawDevelopControls(
            recipe: const RawDevelopRecipe(
              exposure: 0.5,
              warmth: -0.2,
              highlights: 0.6,
            ),
            onAuto: () {},
            onChanged: (_) {},
          ),
        ),
        size: size,
      );

      expect(find.text('Brightness'), findsOneWidget);
      expect(find.text('Warmth'), findsOneWidget);
      expect(find.text('Bring back bright areas'), findsOneWidget);
      expect(find.text('+0.5'), findsOneWidget);
      expect(find.text('-20'), findsOneWidget);
      expect(find.text('60%'), findsOneWidget);
      expect(find.byKey(const ValueKey('raw_develop_auto')), findsOneWidget);
      expect(find.byKey(const ValueKey('raw_develop_reset')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('raw_develop_slider_exposure')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('raw_develop_slider_warmth')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('raw_develop_slider_highlights')),
        findsOneWidget,
      );
      expect(find.text(RawDevelopControls.defaultNote), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('hides Reset at identity and clears recipe when tapped', (
    tester,
  ) async {
    RawDevelopRecipe? changed;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: RawDevelopControls(
          recipe: const RawDevelopRecipe(),
          onAuto: () {},
          onChanged: (r) => changed = r,
        ),
      ),
    );
    expect(find.byKey(const ValueKey('raw_develop_reset')), findsNothing);

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: RawDevelopControls(
          recipe: const RawDevelopRecipe(exposure: 1.0, highlights: 0.5),
          onAuto: () {},
          onChanged: (r) => changed = r,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('raw_develop_reset')));
    expect(changed, const RawDevelopRecipe());
  });

  testWidgets(
    'Auto button invokes callback and shows QuarkLoader while loading',
    (tester) async {
      var autoCalls = 0;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: RawDevelopControls(
            recipe: const RawDevelopRecipe(),
            onAuto: () => autoCalls++,
            onChanged: (_) {},
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('raw_develop_auto')));
      expect(autoCalls, 1);

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: RawDevelopControls(
            recipe: const RawDevelopRecipe(),
            autoLoading: true,
            onAuto: () => autoCalls++,
            onChanged: (_) {},
          ),
        ),
      );
      expect(find.byType(QuarkLoader), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('raw_develop_auto')));
      expect(autoCalls, 1);
    },
  );

  testWidgets('moving sliders calls back with updated recipe', (tester) async {
    RawDevelopRecipe? changed;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: RawDevelopControls(
          recipe: const RawDevelopRecipe(warmth: 0.2),
          onChanged: (r) => changed = r,
        ),
      ),
    );

    final highlights = find.byKey(
      const ValueKey('raw_develop_slider_highlights'),
    );
    await tester.tapAt(tester.getTopRight(highlights) + const Offset(-2, 12));
    expect(changed?.highlights, greaterThan(0.9));
    expect(changed?.warmth, 0.2);
  });
}
