import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/keyboard.dart';
import '../support/pump.dart';

void main() {
  group('QuarkBarChip', () {
    const key = ValueKey('upload');

    Widget chip({
      VoidCallback? onPressed,
      bool active = false,
      String? tooltip,
      bool keepLabel = false,
    }) => Center(
      child: QuarkBarChip(
        key: key,
        icon: QuarkIcons.upload_rounded,
        label: 'Upload',
        onPressed: onPressed,
        active: active,
        tooltip: tooltip,
        keepLabel: keepLabel,
      ),
    );

    testBothViewports('runs its action', (tester, size) async {
      var presses = 0;
      await pumpAt(tester, chip(onPressed: () => presses++), size: size);

      expect(find.byIcon(QuarkIcons.upload_rounded), findsOneWidget);
      await tester.tap(find.byKey(key));
      await tester.pump();

      expect(presses, 1);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('stands as tall as a bar icon button', (
      tester,
      size,
    ) async {
      await pumpAt(tester, chip(onPressed: () {}), size: size);

      expect(
        tester
            .getSize(
              find.descendant(
                of: find.byKey(key),
                matching: find.byType(Material),
              ),
            )
            .height,
        QuarkBarIconButton.size,
      );
      expect(
        tester.getSize(find.byKey(key)).height,
        QuarkBarIconButton.tapTargetSize,
      );
      await expectTapTargetGuidelines(tester);
    });

    testWidgets('wide: shows its label', (tester) async {
      await pumpAt(tester, chip(onPressed: () {}), size: wideViewport);

      expect(find.text('Upload'), findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);
    });

    testWidgets('narrow: gives its label up to the tooltip', (tester) async {
      await pumpAt(tester, chip(onPressed: () {}), size: narrowViewport);

      expect(find.text('Upload'), findsNothing);
      expect(find.byTooltip('Upload'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(key)),
        const Size.square(QuarkBarIconButton.tapTargetSize),
      );
    });

    // #6046: between QuarkAppBar.compactBreakpoint (600) and
    // QuarkBarChip.compactBreakpoint (760) — such as iPhone Duo at 669pt and
    // 678pt — the wide bar carries refresh and app-wide trailing buttons, so
    // chips drop their labels into tooltips while 800pt+ keeps them.
    testWidgets('669–678pt drops the label into a tooltip, 800pt keeps it', (
      tester,
    ) async {
      for (final duoSize in const [Size(669, 951), Size(678, 466)]) {
        await pumpAt(tester, chip(onPressed: () {}), size: duoSize);
        expect(find.text('Upload'), findsNothing, reason: '$duoSize');
        expect(find.byTooltip('Upload'), findsOneWidget, reason: '$duoSize');
      }

      await pumpAt(tester, chip(onPressed: () {}), size: const Size(800, 600));
      expect(find.text('Upload'), findsOneWidget);
    });

    testWidgets('narrow: keeps its label when asked to', (tester) async {
      await pumpAt(
        tester,
        chip(onPressed: () {}, keepLabel: true),
        size: narrowViewport,
      );

      expect(find.text('Upload'), findsOneWidget);
    });

    testWidgets('tints itself with the primary token while active', (
      tester,
    ) async {
      await pumpAt(
        tester,
        chip(onPressed: () {}, active: true),
        brightness: Brightness.light,
      );

      final label = tester.widget<RichText>(
        find.descendant(
          of: find.text('Upload'),
          matching: find.byType(RichText),
        ),
      );
      expect(label.text.style!.color, QuarkTokens.light.primary);
    });

    testWidgets('explains a mode label with its tooltip', (tester) async {
      await pumpAt(
        tester,
        chip(onPressed: () {}, tooltip: 'Add files from this device'),
        size: wideViewport,
      );
      expect(find.byTooltip('Add files from this device'), findsOneWidget);
    });

    testWidgets('is disabled without a callback', (tester) async {
      await pumpAt(tester, chip(), size: wideViewport);

      expect(
        tester.widget<ButtonStyleButton>(find.byType(OutlinedButton)).enabled,
        isFalse,
      );
    });

    // #2606: the label grows past the 36 pixel bar height instead of being cut.
    testLargeText('fits its label', (tester, size) async {
      await pumpAt(
        tester,
        chip(onPressed: () {}, keepLabel: true, tooltip: 'Upload files'),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);
      await expectTapTargetGuidelines(tester);
    });

    // #2604: the button's own border replaced the theme's focus outline, so on
    // its input fill a keyboard user could not see it was focused.
    testWidgets('wears the focus outline while focused', (tester) async {
      await pumpAt(tester, chip(onPressed: () {}));
      expect(buttonSide(tester, find.byKey(key)).width, lessThan(2));

      await tabTo(tester, find.byKey(key));

      final side = buttonSide(tester, find.byKey(key));
      expect(side.color, QuarkTokens.dark.focus);
      expect(side.width, 2);
    });

    // #3645: a tooltip wrapped around the chip left its text on whatever
    // ancestor had a semantics node, which can be the whole page.
    testBothViewports('names only the chip, never a page-sized ancestor', (
      tester,
      size,
    ) async {
      final handle = tester.ensureSemantics();
      for (final tooltip in <String?>['Add files from this device', null]) {
        await pumpAt(
          tester,
          chip(onPressed: () {}, tooltip: tooltip),
          size: size,
        );
        final message = tooltip ?? 'Upload';
        final carriers = find.semantics
            .byPredicate((node) {
              final data = node.getSemanticsData();
              return data.label.contains(message) ||
                  data.tooltip.contains(message);
            })
            .evaluate()
            .toList();

        expect(carriers, hasLength(1), reason: message);
        final node = carriers.single;
        final chipSize = tester.getSize(find.byKey(key));
        expect(node.rect.width, lessThanOrEqualTo(chipSize.width));
        expect(node.rect.height, lessThanOrEqualTo(chipSize.height));
      }
      handle.dispose();
    });
  });

  /// #3194: a plain tap goes to the default device, and the second action
  /// chooses another: a ▾ segment on a wide screen, a long press on a phone.
  group('QuarkBarSplitChip', () {
    const key = ValueKey('upload');
    const choose = ValueKey('upload_choose');

    late List<String> events;
    setUp(() => events = []);

    Widget chip({bool secondary = true, bool enabled = true}) => Center(
      child: QuarkBarSplitChip(
        key: key,
        icon: QuarkIcons.upload_rounded,
        label: 'Upload',
        onPressed: enabled ? () => events.add('plain') : null,
        onSecondaryPressed: secondary ? () => events.add('choose') : null,
      ),
    );

    testBothViewports('a tap runs the plain action, and the second action is '
        'a segment on a wide screen and a long press on a phone', (
      tester,
      size,
    ) async {
      await pumpAt(tester, chip(), size: size);
      final narrow = size == narrowViewport;

      expect(tester.takeException(), isNull);
      expect(find.byKey(choose), narrow ? findsNothing : findsOneWidget);

      await tester.tap(find.byIcon(QuarkIcons.upload_rounded));
      await tester.pump();
      if (narrow) {
        await tester.longPress(find.byIcon(QuarkIcons.upload_rounded));
      } else {
        expect(
          find.descendant(
            of: find.byKey(choose),
            matching: find.byTooltip('Choose device'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(choose));
      }
      await tester.pumpAndSettle();

      expect(events, ['plain', 'choose']);
    });

    testBothViewports('on a wide screen it is one control: two segments in one '
        'border, sharing a hairline, at the bar height', (tester, size) async {
      await pumpAt(tester, chip(), size: size);
      if (size == narrowViewport) {
        expect(find.byType(OutlinedButton), findsNothing);
        return;
      }

      expect(
        find.descendant(
          of: find.byType(QuarkBarSplitChip),
          matching: find.byType(QuarkBarIconButton),
        ),
        findsNothing,
      );
      final segments = find.descendant(
        of: find.byType(QuarkBarSplitChip),
        matching: find.byType(OutlinedButton),
      );
      expect(segments, findsNWidgets(2));
      final label = tester.getRect(segments.first);
      final caret = tester.getRect(segments.last);
      // The ▾ border lies over the label's end border: one line, not two.
      expect(caret.left, label.right - 1);
      expect(caret.height, label.height);
      expect(label.height, QuarkBarIconButton.tapTargetSize);
      // Inside the tap target, the visual is the bar height.
      expect(
        tester
            .getSize(
              find.descendant(
                of: segments.first,
                matching: find.byType(Material),
              ),
            )
            .height,
        QuarkBarIconButton.size,
      );
    });

    testLargeText('the two segments grow together', (tester, size) async {
      await pumpAt(tester, chip(), size: size);
      expect(tester.takeException(), isNull);
      if (size == narrowViewport) return;

      double visual(Finder segment) => tester
          .getSize(
            find.descendant(of: segment, matching: find.byType(Material)),
          )
          .height;
      final segments = find.byType(OutlinedButton);
      expect(visual(segments.first), greaterThan(QuarkBarIconButton.size));
      expect(visual(segments.last), visual(segments.first));
    });

    testBothViewports('without a second action it is a plain chip: no segment '
        'and no long press', (tester, size) async {
      await pumpAt(tester, chip(secondary: false), size: size);

      expect(find.byKey(choose), findsNothing);
      expect(find.byIcon(QuarkIcons.expand_more), findsNothing);
      await tester.longPress(find.byIcon(QuarkIcons.upload_rounded));
      await tester.pumpAndSettle();

      expect(events, isNot(contains('choose')));
    });

    testBothViewports('disabled, neither action runs', (tester, size) async {
      await pumpAt(tester, chip(enabled: false), size: size);

      expect(find.byKey(choose), findsNothing);
      await tester.tap(find.byIcon(QuarkIcons.upload_rounded));
      await tester.longPress(find.byIcon(QuarkIcons.upload_rounded));
      await tester.pumpAndSettle();

      expect(events, isEmpty);
    });
  });

  group('QuarkBarTitle', () {
    Widget inBar(Widget title) => Scaffold(
      appBar: AppBar(title: title, actions: const [SizedBox(width: 96)]),
    );

    testBothViewports('a long title is cut short above its status', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        inBar(
          QuarkBarTitle(
            title: 'A very long document name ' * 6,
            status: 'Saved',
            tooltip: 'Rename',
            onTap: () {},
          ),
        ),
        size: size,
        scaffold: false,
      );
      expect(find.byKey(const ValueKey('bar_title_status')), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);
      expect(
        tester.getRect(find.text('Saved')).top,
        greaterThan(tester.getRect(find.textContaining('A very long')).top),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap reaches onTap', (tester) async {
      var taps = 0;
      await pumpAt(
        tester,
        inBar(
          QuarkBarTitle(
            key: const ValueKey('title'),
            title: 'Notes',
            status: 'Read-only',
            onTap: () => taps++,
          ),
        ),
        scaffold: false,
      );
      await tester.tap(find.byKey(const ValueKey('title')));
      expect(taps, 1);
    });

    testWidgets('no status leaves the title on its own, not tappable', (
      tester,
    ) async {
      await pumpAt(
        tester,
        inBar(const QuarkBarTitle(title: 'Notes')),
        scaffold: false,
      );
      expect(find.byKey(const ValueKey('bar_title_status')), findsNothing);
      expect(find.byType(InkWell), findsNothing);
    });
  });
}
