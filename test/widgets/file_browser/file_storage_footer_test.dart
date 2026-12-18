import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/file_browser/file_storage_footer.dart';
import 'package:quark/widgets/file_browser/file_storage_footer_scope.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

// The footer is the last child of the file browser's Column, so it sits flush
// against the physical bottom edge — the band where iOS draws the home
// indicator and Android its gesture bar. It drew the storage readout and
// progress bar straight into that band (#1598).
//
// These pump the footer under a MediaQuery carrying real device insets, with
// no health reading so it shows its placeholder; the layout is what's under
// test.
void main() {
  // iPhone 15 Pro portrait: 34pt home indicator band.
  const gestureInsets = EdgeInsets.only(top: 59, bottom: 34);
  // Same device rotated: shorter bottom band, insets on the sides.
  const landscapeInsets = EdgeInsets.only(left: 59, right: 59, bottom: 21);

  Future<double> pumpFooter(
    WidgetTester tester, {
    EdgeInsets insets = EdgeInsets.zero,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(padding: insets, viewPadding: insets),
          child: Scaffold(
            body: Column(children: [const Spacer(), const FileStorageFooter()]),
          ),
        ),
      ),
    );
    await tester.pump();
    return tester.view.physicalSize.height / tester.view.devicePixelRatio;
  }

  testWidgets('keeps its contents above the bottom inset', (
    WidgetTester tester,
  ) async {
    final screenHeight = await pumpFooter(tester, insets: gestureInsets);
    final safeBottom = screenHeight - gestureInsets.bottom;

    final controls = <String, Finder>{
      'the storage readout': find.text(kStorageFooterScope),
      'the progress bar': find.byType(QuarkStorageBar),
    };
    for (final entry in controls.entries) {
      expect(
        tester.getRect(entry.value).bottom,
        lessThanOrEqualTo(safeBottom),
        reason: '${entry.key} must clear the home indicator',
      );
    }
  });

  testWidgets('paints the bar through the inset region', (
    WidgetTester tester,
  ) async {
    final screenHeight = await pumpFooter(tester, insets: gestureInsets);

    // The footer itself still reaches the physical bottom edge — only its
    // contents are lifted — so the home indicator sits on the footer's own
    // background instead of on bare page.
    final footer = tester.getRect(find.byType(FileStorageFooter));
    expect(footer.bottom, screenHeight);

    final content = tester.getRect(
      find
          .descendant(
            of: find.byType(FileStorageFooter),
            matching: find.byType(Row),
          )
          .first,
    );
    expect(
      footer.bottom - content.bottom,
      greaterThanOrEqualTo(gestureInsets.bottom),
      reason: 'the painted band below the content has to cover the inset',
    );
  });

  testWidgets('honors the side insets in landscape', (
    WidgetTester tester,
  ) async {
    final screenHeight = await pumpFooter(tester, insets: landscapeInsets);

    expect(
      tester.getRect(find.byType(Icon)).left,
      greaterThanOrEqualTo(landscapeInsets.left),
    );
    expect(
      tester.getRect(find.text(kStorageFooterScope)).bottom,
      lessThanOrEqualTo(screenHeight - landscapeInsets.bottom),
    );
  });

  testWidgets('adds no padding on a device without insets', (
    WidgetTester tester,
  ) async {
    final withoutInsets = await pumpFooter(tester);
    final bare = tester.getRect(find.byType(FileStorageFooter)).height;
    expect(
      tester.getRect(find.byType(FileStorageFooter)).bottom,
      withoutInsets,
    );

    final screenHeight = await pumpFooter(tester, insets: gestureInsets);
    expect(screenHeight, withoutInsets);
    expect(
      tester.getRect(find.byType(FileStorageFooter)).height,
      bare + gestureInsets.bottom,
      reason: 'the inset is the only thing that grows the footer',
    );
  });

  // The page owns the reading and refreshes it; the footer has to show
  // whatever it is handed on each rebuild rather than a value it cached once
  // (#2151).
  testWidgets('shows the reading it is rebuilt with', (
    WidgetTester tester,
  ) async {
    FileStorageFooterScope reading(int usedGiB) => FileStorageFooterScope(
      label: kStorageFooterScope,
      explanation: kStorageFooterExplanation,
      usedBytes: usedGiB << 30,
      totalBytes: 100 << 30,
    );
    Future<void> pumpWith(FileStorageFooterScope scope) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              FileStorageFooter(scope: scope),
            ],
          ),
        ),
      ),
    );

    await pumpWith(
      const FileStorageFooterScope(
        label: kStorageFooterScope,
        explanation: kStorageFooterExplanation,
      ),
    );
    expect(find.text(kStorageFooterScope), findsOneWidget);

    await pumpWith(reading(10));
    expect(find.textContaining('10.0 GB / 100.0 GB'), findsOneWidget);
    expect(find.text('10%'), findsOneWidget);

    await pumpWith(reading(25));
    expect(find.textContaining('25.0 GB / 100.0 GB'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
  });

  /// #2024: the footer showed "38.7 GB / 125 GB" beside "No files yet" on a
  /// brand-new Quark, which reads as the appliance having eaten the disk
  /// before the owner put anything on it. The figure is the whole device, and
  /// now says so.
  testWidgets('names the scope of the figure it shows', (tester) async {
    await pumpFooter(tester);

    expect(find.textContaining(kStorageFooterScope), findsOneWidget);
    expect(find.byTooltip(kStorageFooterExplanation), findsOneWidget);
  });

  /// #2895: in a view showing more than one drive, the label and tooltip
  /// say so rather than calling the sum the device's own storage.
  testWidgets('names a scope of several drives', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Spacer(),
              FileStorageFooter(
                scope: FileStorageFooterScope(
                  label: kStorageFooterAllDrives,
                  explanation: kStorageFooterAllDrivesExplanation,
                  usedBytes: 12 << 30,
                  totalBytes: 1828 << 30,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    expect(
      find.text('$kStorageFooterAllDrives  ·  12.0 GB / 1.8 TB'),
      findsOneWidget,
    );
    expect(find.byTooltip(kStorageFooterAllDrivesExplanation), findsOneWidget);
    expect(find.textContaining(kStorageFooterScope), findsNothing);
    expect(find.text('1%'), findsOneWidget);
  });

  testWidgets('survives a phone-width bar with the scope in the label', (
    tester,
  ) async {
    setViewport(tester, const Size(360, 640));

    await pumpFooter(tester);

    expect(tester.takeException(), isNull);
  });

  // #2447: a Flexible label beside an Expanded bar split the free width in
  // half; the label used a sliver of its half and the rest sat empty after
  // the percentage. The bar has to take all of it, on a phone as well.
  for (final size in const [Size(1280, 800), Size(360, 640)]) {
    testWidgets('spans the row at ${size.width.toInt()} wide', (tester) async {
      setViewport(tester, size);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Spacer(),
                const FileStorageFooter(
                  scope: FileStorageFooterScope(
                    label: kStorageFooterScope,
                    explanation: kStorageFooterExplanation,
                    usedBytes: 62 << 30,
                    totalBytes: 124 << 30,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final label = tester.getRect(find.textContaining(kStorageFooterScope));
      final bar = tester.getRect(find.byType(QuarkStorageBar));
      final pct = tester.getRect(find.text('50%'));
      expect(
        bar.left - label.right,
        inInclusiveRange(0, 32),
        reason: 'the bar starts near the label',
      );
      expect(
        pct.left - bar.right,
        inInclusiveRange(0, 32),
        reason: 'the bar reaches the percentage',
      );
      expect(
        size.width - pct.right,
        inInclusiveRange(0, 32),
        reason: 'the percentage sits near the right edge',
      );
    });
  }

  // #4226: on a phone the footer was a thin bar whose figures were cut off.
  // It now reads the scope, the bar and how much of it is used.
  for (final size in const [Size(1280, 800), Size(360, 640)]) {
    testWidgets('a compact footer reads N% used at ${size.width.toInt()}', (
      tester,
    ) async {
      setViewport(tester, size);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Spacer(),
                FileStorageFooter(
                  compact: true,
                  scope: FileStorageFooterScope(
                    label: kStorageFooterScope,
                    explanation: kStorageFooterExplanation,
                    usedBytes: 38 * (1 << 30),
                    totalBytes: 100 * (1 << 30),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Device storage'), findsOneWidget);
      expect(find.text('38% used'), findsOneWidget);
      expect(find.byType(QuarkStorageBar), findsOneWidget);
      expect(
        tester.getRect(find.text('Device storage')).right,
        lessThan(tester.getRect(find.byType(QuarkStorageBar)).left),
      );
      expect(
        tester.getRect(find.byType(QuarkStorageBar)).right,
        lessThan(tester.getRect(find.text('38% used')).left),
      );
    });
  }
}
