import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

List<BookSelectionAction> _standardActions(List<String> tapped) => [
  BookSelectionAction(
    id: 'copy',
    label: 'Copy',
    icon: QuarkIcons.content_copy,
    onPressed: () => tapped.add('copy'),
  ),
  BookSelectionAction(
    id: 'search_web',
    label: 'Search the web',
    icon: QuarkIcons.search,
    onPressed: () => tapped.add('search_web'),
  ),
  BookSelectionAction(
    id: 'share',
    label: 'Share',
    icon: QuarkIcons.share_outlined,
    onPressed: () => tapped.add('share'),
  ),
];

/// Floating selection menu (#4866): action list, viewport containment, never
/// covering the selection, reader palette tokens, and tap targets.
void main() {
  testBothViewports('renders actions and fires each callback', (
    tester,
    size,
  ) async {
    final tapped = <String>[];
    await pumpAt(
      tester,
      Center(child: QuarkBookSelectionMenu(actions: _standardActions(tapped))),
      size: size,
    );

    expect(find.byKey(const ValueKey('book_selection_menu')), findsOneWidget);
    await expectTapTargetGuidelines(tester);

    for (final id in ['copy', 'search_web', 'share']) {
      await tester.tap(find.byKey(ValueKey('book_selection_action_$id')));
      await tester.pump();
    }
    expect(tapped, ['copy', 'search_web', 'share']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty actions list draws nothing', (tester) async {
    await pumpAt(tester, const QuarkBookSelectionMenu(actions: []));
    expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'stays inside the screen and never covers the selection near every edge',
    (tester, size) async {
      final cases = <Rect>[
        // Mid-screen selection: menu goes above.
        Rect.fromLTWH(size.width * 0.3, size.height * 0.45, 110, 28),
        // Top-left selection: menu flips below and clamps inside left edge.
        const Rect.fromLTWH(4, 6, 90, 28),
        // Top-right selection: menu flips below and clamps inside right edge.
        Rect.fromLTWH(size.width - 84, 8, 80, 28),
        // Bottom-right selection: menu goes above and clamps inside right edge.
        Rect.fromLTWH(size.width - 96, size.height - 44, 92, 28),
      ];

      for (final selectionRect in cases) {
        await pumpAt(
          tester,
          SizedBox.expand(
            child: QuarkBookSelectionMenu(
              selectionRect: selectionRect,
              actions: _standardActions([]),
            ),
          ),
          size: size,
        );

        final menuRect = tester.getRect(
          find.byKey(const ValueKey('book_selection_menu')),
        );
        expect(
          menuRect.left,
          greaterThanOrEqualTo(0),
          reason: 'menu must stay inside left edge for $selectionRect',
        );
        expect(
          menuRect.right,
          lessThanOrEqualTo(size.width),
          reason: 'menu must stay inside right edge for $selectionRect',
        );
        expect(
          menuRect.top,
          greaterThanOrEqualTo(0),
          reason: 'menu must stay inside top edge for $selectionRect',
        );
        expect(
          menuRect.bottom,
          lessThanOrEqualTo(size.height),
          reason: 'menu must stay inside bottom edge for $selectionRect',
        );
        expect(
          menuRect.overlaps(selectionRect),
          isFalse,
          reason: 'menu $menuRect must never cover selection $selectionRect',
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('wraps a long list of actions inside a 360px viewport', (
    tester,
  ) async {
    final many = [
      for (final (id, label) in const [
        ('copy', 'Copy'),
        ('highlight', 'Highlight'),
        ('note', 'Note'),
        ('lookup', 'Look up'),
        ('search_book', 'Search in book'),
        ('search_web', 'Search the web'),
        ('share', 'Share'),
      ])
        BookSelectionAction(
          id: id,
          label: label,
          icon: QuarkIcons.search,
          onPressed: () {},
        ),
    ];

    const selectionRect = Rect.fromLTWH(20, 280, 140, 28);
    await pumpAt(
      tester,
      SizedBox.expand(
        child: QuarkBookSelectionMenu(
          selectionRect: selectionRect,
          actions: many,
        ),
      ),
      size: narrowViewport,
    );

    final menuRect = tester.getRect(
      find.byKey(const ValueKey('book_selection_menu')),
    );
    expect(menuRect.left, greaterThanOrEqualTo(0));
    expect(menuRect.right, lessThanOrEqualTo(narrowViewport.width));
    expect(menuRect.top, greaterThanOrEqualTo(0));
    expect(menuRect.bottom, lessThanOrEqualTo(narrowViewport.height));
    expect(menuRect.overlaps(selectionRect), isFalse);
    expect(tester.takeException(), isNull);
  });

  testLargeText('holds together at 200% text scale', (tester, size) async {
    await pumpAt(
      tester,
      Center(child: QuarkBookSelectionMenu(actions: _standardActions([]))),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });

  testWidgets('uses reader palette tokens when themed or passed a palette', (
    tester,
  ) async {
    final sepia = QuarkReaderPalettes.standard.sepia;
    final expectedCard = sepia.tokensOver(QuarkTokens.light).card;

    await pumpAt(
      tester,
      Center(
        child: QuarkBookSelectionMenu(
          palette: sepia,
          actions: _standardActions([]),
        ),
      ),
      brightness: Brightness.light,
    );

    final material = tester.widget<Material>(
      find.byKey(const ValueKey('book_selection_menu')),
    );
    expect(material.color, expectedCard);
  });
}
