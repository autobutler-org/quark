import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The reader's panel beside the page (#4846): under it on a phone, beside
/// it on a wide screen, never over it, and keyed by its prefix.
void main() {
  late int closed;

  setUp(() => closed = 0);

  Widget panel({bool isOpen = true, double maxHeightFactor = 0.5}) =>
      QuarkReaderPanel(
        isOpen: isOpen,
        page: const SizedBox.expand(key: ValueKey('page')),
        title: 'Contents',
        keyPrefix: 'test',
        maxHeightFactor: maxHeightFactor,
        onClose: () => closed++,
        child: ListView(
          children: [
            for (var i = 0; i < 30; i++)
              SizedBox(height: 56, child: Text('Row $i')),
          ],
        ),
      );

  final page = find.byKey(const ValueKey('page'));
  final sheet = find.byKey(const ValueKey('test_panel'));

  testBothViewports('sits beside the page, never over it', (
    tester,
    size,
  ) async {
    await pumpAt(tester, panel(maxHeightFactor: 0.7), size: size);
    final pageRect = tester.getRect(page);
    final panelRect = tester.getRect(sheet);
    expect(pageRect.overlaps(panelRect), isFalse);
    if (size == narrowViewport) {
      expect(panelRect.top, greaterThanOrEqualTo(pageRect.bottom));
      expect(panelRect.height, lessThanOrEqualTo(size.height * 0.7));
    } else {
      expect(panelRect.left, greaterThanOrEqualTo(pageRect.right));
      expect(panelRect.width, QuarkReaderPanel.sideWidth);
    }
    expect(find.text('Contents'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows only the page while closed', (tester, size) async {
    await pumpAt(tester, panel(isOpen: false), size: size);
    expect(sheet, findsNothing);
    expect(tester.getSize(page), tester.getSize(find.byType(Scaffold)));
  });

  testWidgets('close calls back', (tester) async {
    await pumpAt(tester, panel(), size: narrowViewport);
    await tester.tap(find.byKey(const ValueKey('test_close')));
    expect(closed, 1);
  });

  testBothViewports('opening and closing keeps the page\'s state', (
    tester,
    size,
  ) async {
    Widget withPage({required bool isOpen}) => QuarkReaderPanel(
      isOpen: isOpen,
      page: const TextField(key: ValueKey('kept')),
      title: 'Contents',
      onClose: () {},
      child: const SizedBox(height: 120),
    );
    await pumpAt(tester, withPage(isOpen: false), size: size);
    await tester.enterText(find.byKey(const ValueKey('kept')), 'page 87');
    await pumpAt(tester, withPage(isOpen: true), size: size);
    expect(find.text('page 87'), findsOneWidget);
    await pumpAt(tester, withPage(isOpen: false), size: size);
    expect(find.text('page 87'), findsOneWidget);
  });
}
