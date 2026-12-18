import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The "Text and page" panel: where it sits beside the page at each width,
/// that it never covers the whole page, and its close and reset buttons.
void main() {
  late List<String> events;

  setUp(() => events = []);

  Widget sheet({
    bool isOpen = true,
    int sections = 2,
    VoidCallback? onShowTips,
  }) => QuarkReaderSettingsSheet(
    isOpen: isOpen,
    page: const SizedBox.expand(key: ValueKey('page')),
    sections: [
      for (var i = 0; i < sections; i++)
        SizedBox(height: 120, child: Text('Section $i')),
    ],
    onShowTips: onShowTips,
    onReset: () => events.add('reset'),
    onClose: () => events.add('close'),
  );

  final page = find.byKey(const ValueKey('page'));
  final panel = find.byKey(const ValueKey('reader_settings_panel'));

  testBothViewports('shows only the page while closed', (tester, size) async {
    await pumpAt(tester, sheet(isOpen: false), size: size);
    expect(panel, findsNothing);
    expect(tester.getSize(page), tester.getSize(find.byType(Scaffold)));
  });

  testBothViewports('never covers the page, however many sections', (
    tester,
    size,
  ) async {
    await pumpAt(tester, sheet(sections: 8), size: size);
    final pageRect = tester.getRect(page);
    final panelRect = tester.getRect(panel);
    expect(pageRect.overlaps(panelRect), isFalse);
    if (size == narrowViewport) {
      expect(panelRect.top, greaterThanOrEqualTo(pageRect.top));
      expect(
        pageRect.height,
        greaterThanOrEqualTo(size.height / 2),
        reason: 'the top half of the page shows on a phone',
      );
    } else {
      expect(panelRect.left, greaterThanOrEqualTo(pageRect.right));
      expect(panelRect.width, QuarkReaderSettingsSheet.sideWidth);
      expect(pageRect.height, size.height);
    }
    expect(tester.takeException(), isNull);
  });

  testBothViewports('reset is reachable at the bottom of the scroll', (
    tester,
    size,
  ) async {
    await pumpAt(tester, sheet(sections: 8), size: size);
    final reset = find.byKey(const ValueKey('reader_reset'));
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    expect(events, ['reset']);
  });

  testWidgets('close calls back', (tester) async {
    await pumpAt(tester, sheet(), size: narrowViewport);
    await tester.tap(find.byKey(const ValueKey('reader_settings_close')));
    expect(events, ['close']);
  });

  testWidgets('Show reading tips shows when wired and calls back', (
    tester,
  ) async {
    final tips = find.byKey(const ValueKey('reader_show_tips'));
    await pumpAt(tester, sheet(), size: narrowViewport);
    expect(tips, findsNothing);

    await pumpAt(
      tester,
      sheet(onShowTips: () => events.add('tips')),
      size: narrowViewport,
    );
    await tester.ensureVisible(tips);
    await tester.pumpAndSettle();
    await tester.tap(tips);
    expect(events, ['tips']);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      sheet(onShowTips: () => events.add('tips')),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('exposes labeled slider, boldness, and panel controls', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(
      tester,
      QuarkReaderSettingsSheet(
        isOpen: true,
        page: const SizedBox.expand(),
        sections: [
          QuarkReaderTextSizeControl(step: 6, stepCount: 12, onChanged: (_) {}),
          QuarkReaderBoldnessControl(
            weights: const [
              FontWeight.w400,
              FontWeight.w500,
              FontWeight.w600,
              FontWeight.w700,
            ],
            selected: 1,
            onChanged: (_) {},
          ),
        ],
        onReset: () {},
        onClose: () {},
      ),
      size: wideViewport,
    );

    expect(
      tester.getSemantics(find.byKey(const ValueKey('reader_size_slider'))),
      matchesSemantics(
        isSlider: true,
        isFocusable: true,
        hasFocusAction: true,
        hasEnabledState: true,
        isEnabled: true,
        label: 'Text size',
        value: '7 of 12',
        increasedValue: '8 of 12',
        decreasedValue: '6 of 12',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('reader_bold_1')))
          .getSemanticsData()
          .label,
      'Boldness 2 of 4',
    );
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('reader_bold_1')))
          .getSemanticsData()
          .flagsCollection
          .isSelected,
      Tristate.isTrue,
    );
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('reader_settings_close')))
          .getSemanticsData()
          .tooltip,
      'Close',
    );
    semantics.dispose();
  });
}
