/// Tests for [QuarkSheet] and [showQuarkSheet], the one bottom sheet every
/// sheet in the app goes through.
///
/// Guards #2585: a sheet whose content was taller than a phone filled the
/// whole screen, left no scrim to tap, had no close button, and gave every
/// drag to its scroll view, so on a phone it could not be closed at all.
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A page with one button that opens a sheet around [body], recording what
/// the sheet completed with in [results].
Widget _opener(Widget body, List<String?> results) => Builder(
  builder: (context) => Center(
    child: TextButton(
      key: const ValueKey('open'),
      onPressed: () async {
        results.add(
          await showQuarkSheet<String>(
            context,
            title: 'Members',
            builder: (_) => body,
          ),
        );
      },
      child: const Text('Open'),
    ),
  ),
);

/// Content far taller than any viewport.
final Widget _tallBody = Column(
  children: [
    for (var i = 0; i < 60; i++)
      SizedBox(height: 48, child: Text('Member $i with a long name ' * 3)),
  ],
);

Future<void> _open(
  WidgetTester tester,
  Size size,
  List<String?> results, {
  Widget? body,
  Brightness brightness = Brightness.dark,
}) async {
  await pumpAt(
    tester,
    _opener(body ?? _tallBody, results),
    size: size,
    brightness: brightness,
  );
  await tester.tap(find.byKey(const ValueKey('open')));
  await tester.pumpAndSettle();
  expect(find.byType(QuarkSheet), findsOneWidget);
}

void main() {
  _squeezedSheetTests();
  testBothViewports('the close button closes the sheet', (tester, size) async {
    final results = <String?>[];
    await _open(tester, size, results);
    await tester.tap(find.byKey(const ValueKey('quark_sheet_close')));
    await tester.pumpAndSettle();
    expect(find.byType(QuarkSheet), findsNothing);
    expect(results, [null]);
  });

  testBothViewports('tall content stays under the cap and scrolls inside it', (
    tester,
    size,
  ) async {
    await _open(tester, size, []);
    final sheet = tester.getRect(find.byType(QuarkSheet));
    expect(sheet.height, lessThanOrEqualTo(size.height * 0.85));
    expect(sheet.top, greaterThan(0));

    // The content scrolls; the header does not move.
    final titleTop = tester.getTopLeft(find.text('Members')).dy;
    await tester.drag(
      find.text('Member 5 with a long name ' * 3),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuarkSheet), findsOneWidget);
    expect(tester.getTopLeft(find.text('Members')).dy, titleTop);
  });

  testBothViewports('a tap on the scrim above the sheet closes it', (
    tester,
    size,
  ) async {
    final results = <String?>[];
    await _open(tester, size, results);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(QuarkSheet), findsNothing);
    expect(results, [null]);
  });

  for (final (part, finder) in [
    ('handle', find.byKey(const ValueKey('quark_sheet_handle'))),
    ('header', find.text('Members')),
  ]) {
    testBothViewports('a swipe down on the $part closes it', (
      tester,
      size,
    ) async {
      await _open(tester, size, []);
      await tester.drag(finder, Offset(0, size.height));
      await tester.pumpAndSettle();
      expect(find.byType(QuarkSheet), findsNothing);
    });
  }

  testBothViewports('system back closes it', (tester, size) async {
    await _open(tester, size, []);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(QuarkSheet), findsNothing);
  });

  testBothViewports('moves clear of the keyboard', (tester, size) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await _open(tester, size, [], body: const TextField());
    final field = tester.getRect(find.byType(TextField));
    expect(field.bottom, lessThanOrEqualTo(size.height - 300));
    expect(tester.takeException(), isNull);
  });

  testBothViewports('fires onClose once when drawn directly', (
    tester,
    size,
  ) async {
    final closes = <String>[];
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkSheet(
          title: 'Members',
          onClose: () => closes.add('close'),
          child: _tallBody,
        ),
      ),
      size: size,
    );
    expect(
      tester.getSize(find.byType(QuarkSheet)).height,
      lessThanOrEqualTo(size.height * QuarkSheet.maxHeightFactor),
    );
    await tester.tap(find.byKey(const ValueKey('quark_sheet_close')));
    await tester.pump();
    expect(closes, ['close']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'hands a list that scrolls itself the space under the cap',
    (tester, size) async {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkSheet(
            title: 'Members',
            onClose: () {},
            scrollable: false,
            child: ListView(
              children: [
                for (var i = 0; i < 60; i++) ListTile(title: Text('Member $i')),
              ],
            ),
          ),
        ),
        size: size,
      );
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(
        tester.getSize(find.byType(QuarkSheet)).height,
        lessThanOrEqualTo(size.height * QuarkSheet.maxHeightFactor),
      );
      await tester.drag(find.text('Member 3'), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(find.text('Member 3'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

/// #3364: a sheet handed a sliver of height while its route transitions laid
/// its handle and header out in a 1x1 box and logged "A RenderFlex overflowed
/// by 51 pixels on the bottom".
void _squeezedSheetTests() {
  testBothViewports('a sheet squeezed to a sliver does not overflow', (
    tester,
    size,
  ) async {
    for (final box in [const Size(1, 1), Size(size.width, 20)]) {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox.fromSize(
            size: box,
            child: QuarkSheet(
              title: 'Add to album',
              onClose: () {},
              child: const Text('content'),
            ),
          ),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull, reason: 'at $box');
    }
  });

  testBothViewports('sidePanelOnWide is a side panel only on a wide screen', (
    tester,
    size,
  ) async {
    final results = <String?>[];
    await pumpAt(
      tester,
      Builder(
        builder: (context) => Center(
          child: TextButton(
            key: const ValueKey('open'),
            onPressed: () async => results.add(
              await showQuarkSheet<String>(
                context,
                title: 'About this book',
                sidePanelOnWide: true,
                builder: (_) => const Text('Body'),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
      size: size,
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();

    final wide = size.width >= QuarkAppBar.compactBreakpoint;
    final panel = find.byKey(const ValueKey('quark_sheet_side_panel'));
    expect(panel, wide ? findsOneWidget : findsNothing);
    expect(
      find.byKey(const ValueKey('quark_sheet_handle')),
      wide ? findsNothing : findsOneWidget,
    );
    if (wide) {
      final rect = tester.getRect(panel);
      expect(rect.width, QuarkSheet.sidePanelWidth);
      expect(rect.right, size.width);
      expect(rect.height, size.height);
    }
    expect(find.text('Body'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quark_sheet_close')));
    await tester.pumpAndSettle();
    expect(find.text('Body'), findsNothing);
    expect(results, [null]);
  });

  testWidgets('a side panel fades rather than slides under reduced motion', (
    tester,
  ) async {
    reduceMotion(tester);
    await pumpAt(
      tester,
      Builder(
        builder: (context) => TextButton(
          key: const ValueKey('open'),
          onPressed: () => showQuarkSheet<void>(
            context,
            title: 'About',
            sidePanelOnWide: true,
            builder: (_) => const Text('Body'),
          ),
          child: const Text('Open'),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('quark_sheet_side_panel')),
        matching: find.byType(SlideTransition),
      ),
      findsNothing,
    );
    await tester.pumpAndSettle();
  });

  testWidgets(
    'sidePanelOnWide adapts live and preserves state across 466x678, 669x951, and 951x669',
    (tester) async {
      final results = <String?>[];
      await pumpAt(
        tester,
        Builder(
          builder: (context) => Center(
            child: TextButton(
              key: const ValueKey('open'),
              onPressed: () async => results.add(
                await showQuarkSheet<String>(
                  context,
                  title: 'Comments',
                  sidePanelOnWide: true,
                  builder: (sheetContext) => _StatefulDraftBody(
                    onSubmit: (value) => Navigator.of(sheetContext).pop(value),
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
        size: _duoOuterPortrait,
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();

      final panel = find.byKey(const ValueKey('quark_sheet_side_panel'));
      final handle = find.byKey(const ValueKey('quark_sheet_handle'));

      // Outer folded portrait (466 x 678): bottom sheet.
      expect(panel, findsNothing);
      expect(handle, findsOneWidget);
      expect(
        tester.getSize(find.byType(QuarkSheet)).width,
        _duoOuterPortrait.width,
      );
      expect(
        tester.getSize(find.byType(QuarkSheet)).height,
        lessThanOrEqualTo(
          _duoOuterPortrait.height * QuarkSheet.maxHeightFactor,
        ),
      );
      expect(tester.takeException(), isNull);

      await tester.enterText(
        find.byKey(const ValueKey('draft_field')),
        'Foldable draft',
      );
      await tester.tap(find.byKey(const ValueKey('draft_increment')));
      await tester.pump();
      expect(find.text('Count: 1'), findsOneWidget);

      // Unfold to inner portrait (669 x 951): side panel, state preserved.
      tester.view.physicalSize = _duoInnerPortrait;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(panel, findsOneWidget);
      expect(handle, findsNothing);
      expect(tester.getRect(panel).width, QuarkSheet.sidePanelWidth);
      expect(tester.getRect(panel).right, _duoInnerPortrait.width);
      expect(tester.getRect(panel).height, _duoInnerPortrait.height);
      expect(find.text('Foldable draft'), findsOneWidget);
      expect(find.text('Count: 1'), findsOneWidget);

      // Rotate to inner landscape (951 x 669): side panel, state preserved.
      tester.view.physicalSize = _duoInnerLandscape;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(panel, findsOneWidget);
      expect(handle, findsNothing);
      expect(tester.getRect(panel).width, QuarkSheet.sidePanelWidth);
      expect(tester.getRect(panel).right, _duoInnerLandscape.width);
      expect(tester.getRect(panel).height, _duoInnerLandscape.height);
      expect(find.text('Foldable draft'), findsOneWidget);
      expect(find.text('Count: 1'), findsOneWidget);

      // Fold back to outer portrait (466 x 678): bottom sheet, state preserved.
      tester.view.physicalSize = _duoOuterPortrait;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(panel, findsNothing);
      expect(handle, findsOneWidget);
      expect(
        tester.getSize(find.byType(QuarkSheet)).width,
        _duoOuterPortrait.width,
      );
      expect(find.text('Foldable draft'), findsOneWidget);
      expect(find.text('Count: 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('draft_submit')));
      await tester.pumpAndSettle();
      expect(find.byType(QuarkSheet), findsNothing);
      expect(results, ['Foldable draft:1']);
    },
  );

  testWidgets(
    'sidePanelOnWide opened at 669x951 folds to a swipeable bottom sheet at 466x678',
    (tester) async {
      final results = <String?>[];
      await pumpAt(
        tester,
        Builder(
          builder: (context) => Center(
            child: TextButton(
              key: const ValueKey('open'),
              onPressed: () async => results.add(
                await showQuarkSheet<String>(
                  context,
                  title: 'About this book',
                  sidePanelOnWide: true,
                  builder: (sheetContext) => _StatefulDraftBody(
                    onSubmit: (value) => Navigator.of(sheetContext).pop(value),
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
        size: _duoInnerPortrait,
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();

      final panel = find.byKey(const ValueKey('quark_sheet_side_panel'));
      final handle = find.byKey(const ValueKey('quark_sheet_handle'));
      expect(panel, findsOneWidget);
      expect(handle, findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('draft_field')),
        'From wide',
      );
      await tester.tap(find.byKey(const ValueKey('draft_increment')));
      await tester.pump();

      tester.view.physicalSize = _duoOuterPortrait;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(panel, findsNothing);
      expect(handle, findsOneWidget);
      expect(
        tester.getSize(find.byType(QuarkSheet)).width,
        _duoOuterPortrait.width,
      );
      expect(find.text('From wide'), findsOneWidget);
      expect(find.text('Count: 1'), findsOneWidget);

      await tester.drag(handle, Offset(0, _duoOuterPortrait.height));
      await tester.pumpAndSettle();
      expect(find.byType(QuarkSheet), findsNothing);
      expect(results, [null]);
    },
  );
}

const Size _duoOuterPortrait = Size(466, 678);
const Size _duoInnerPortrait = Size(669, 951);
const Size _duoInnerLandscape = Size(951, 669);

class _StatefulDraftBody extends StatefulWidget {
  const _StatefulDraftBody({required this.onSubmit});

  final ValueChanged<String> onSubmit;

  @override
  State<_StatefulDraftBody> createState() => _StatefulDraftBodyState();
}

class _StatefulDraftBodyState extends State<_StatefulDraftBody> {
  final TextEditingController _controller = TextEditingController();
  int _count = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(key: const ValueKey('draft_field'), controller: _controller),
        Text('Count: $_count'),
        TextButton(
          key: const ValueKey('draft_increment'),
          onPressed: () => setState(() => _count++),
          child: const Text('Increment'),
        ),
        TextButton(
          key: const ValueKey('draft_submit'),
          onPressed: () => widget.onSubmit('${_controller.text}:$_count'),
          child: const Text('Submit'),
        ),
      ],
    );
  }
}
