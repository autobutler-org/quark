import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The PDF View section: a button per mode and per fit, the chosen ones
/// filled, and the cover switch only with two pages.
void main() {
  late List<Object> events;

  setUp(() => events = []);

  Widget control({
    PdfViewMode mode = PdfViewMode.onePage,
    PdfPageFit fit = PdfPageFit.wholePage,
    bool coverAlone = true,
    bool trimMargins = false,
    bool withTrim = true,
  }) => Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderPdfViewControl(
      mode: mode,
      fit: fit,
      coverAlone: coverAlone,
      trimMargins: trimMargins,
      onModeChanged: events.add,
      onFitChanged: events.add,
      onCoverAloneChanged: events.add,
      onTrimMarginsChanged: withTrim ? events.add : null,
    ),
  );

  testBothViewports('each mode and fit calls back with itself', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(), size: size);
    for (final mode in PdfViewMode.values) {
      await tester.tap(find.byKey(ValueKey('reader_pdf_mode_${mode.name}')));
    }
    for (final fit in PdfPageFit.values) {
      await tester.tap(find.byKey(ValueKey('reader_pdf_fit_${fit.name}')));
    }
    expect(events, [...PdfViewMode.values, ...PdfPageFit.values]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fills the chosen mode and fit', (tester) async {
    await pumpAt(
      tester,
      control(mode: PdfViewMode.scrolling, fit: PdfPageFit.pageWidth),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_pdf_mode_scrolling'))),
      isA<FilledButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_pdf_mode_onePage'))),
      isA<OutlinedButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_pdf_fit_pageWidth'))),
      isA<FilledButton>(),
    );
  });

  testWidgets('the cover switch shows only with two pages', (tester) async {
    await pumpAt(tester, control());
    expect(find.byKey(const ValueKey('reader_pdf_cover_alone')), findsNothing);

    await pumpAt(tester, control(mode: PdfViewMode.twoPages));
    expect(
      find.byKey(const ValueKey('reader_pdf_cover_alone')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('reader_pdf_cover_alone')));
    expect(events, [false]);
  });

  testWidgets('the trim margins switch reports changes and hides when null', (
    tester,
  ) async {
    await pumpAt(tester, control(withTrim: false));
    expect(find.byKey(const ValueKey('reader_pdf_trim_margins')), findsNothing);

    await pumpAt(tester, control(trimMargins: false));
    expect(
      find.byKey(const ValueKey('reader_pdf_trim_margins')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('reader_pdf_trim_margins')));
    expect(events, [true]);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(mode: PdfViewMode.twoPages), size: size);
    await expectTapTargetGuidelines(tester);
  });
}
