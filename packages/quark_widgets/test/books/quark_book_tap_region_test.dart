// cspell:ignore OEBPS

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The middle-third tap that shows and hides a reader's bars: where it
/// counts, what is not a tap, and that the book's own text selection under
/// it does not swallow it.
void main() {
  late int taps;

  setUp(() => taps = 0);

  Widget region({Widget? child}) => QuarkBookTapRegion(
    onCenterTap: () => taps++,
    child: child ?? const SizedBox.expand(key: ValueKey('page')),
  );

  testBothViewports('counts a tap in the middle third only', (
    tester,
    size,
  ) async {
    await pumpAt(tester, region(), size: size);
    final rect = tester.getRect(find.byKey(const ValueKey('page')));

    await tester.tapAt(rect.center);
    expect(taps, 1);
    await tester.tapAt(Offset(rect.left + rect.width / 6, rect.center.dy));
    await tester.tapAt(Offset(rect.right - rect.width / 6, rect.center.dy));
    expect(taps, 1, reason: 'the side thirds are for turning pages');
  });

  testWidgets('a drag, a long press and a second finger are not taps', (
    tester,
  ) async {
    await pumpAt(tester, region());
    final center = tester.getCenter(find.byKey(const ValueKey('page')));

    await tester.dragFrom(center, const Offset(0, -120));
    await tester.longPressAt(center);
    final first = await tester.startGesture(center);
    final second = await tester.startGesture(center + const Offset(40, 0));
    await second.up();
    await first.up();
    expect(taps, 0);
  });

  testWidgets('a secondary mouse button is not a tap', (tester) async {
    await pumpAt(tester, region());
    final center = tester.getCenter(find.byKey(const ValueKey('page')));
    await tester.tapAt(
      center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    expect(taps, 0);
  });

  testWidgets('a tap over a book still counts', (tester) async {
    const blocks = [
      QuarkDocumentParagraph(
        runs: [QuarkDocumentRun(text: 'Call me Ishmael.')],
        characters: 16,
      ),
    ];
    await pumpAt(
      tester,
      region(
        child: QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => const BookChapterLoaded(blocks),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.byType(QuarkBookView)));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets(
    'tapping a link or ignored picture does not count as center tap',
    (tester) async {
      var imageTaps = 0;
      const blocks = [
        QuarkDocumentImage(
          part: 'OEBPS/whale.png',
          alt: 'A whale',
          width: 400,
          height: 300,
        ),
      ];
      await pumpAt(
        tester,
        region(
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => const BookChapterLoaded(blocks),
            onImageTap: (_) => imageTaps++,
            imageBuilder: (_, _) => const ColoredBox(color: Colors.grey),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book_block_0_0')));
      await tester.pumpAndSettle();
      expect(imageTaps, 1);
      expect(taps, 0);
    },
  );

  testBothViewports('onTap reports a tap anywhere in the region', (
    tester,
    size,
  ) async {
    var anyTaps = 0;
    await pumpAt(
      tester,
      QuarkBookTapRegion(
        onCenterTap: () => taps++,
        onTap: () => anyTaps++,
        child: const SizedBox.expand(key: ValueKey('page')),
      ),
      size: size,
    );
    final rect = tester.getRect(find.byKey(const ValueKey('page')));

    await tester.tapAt(Offset(rect.left + rect.width / 6, rect.center.dy));
    await tester.tapAt(rect.center);
    await tester.tapAt(Offset(rect.right - rect.width / 6, rect.center.dy));
    expect(anyTaps, 3);
    expect(taps, 0, reason: 'onTap takes precedence over onCenterTap');
  });
}
