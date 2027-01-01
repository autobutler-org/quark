import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/document_editor/document_more_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' as tap;

/// The Docs More sheet (#6095): Download names the format it saves in, with
/// **Other formats…** right under it, and the rows fit a phone.
void main() {
  late List<String> taps;

  setUp(() => taps = []);

  Future<void> open(
    WidgetTester tester, {
    required bool phone,
    String downloadLabel = 'Download as Word',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showQuarkSheet<void>(
                context,
                title: phone ? 'More' : 'Download or print',
                builder: (_) => DocumentMoreSheet(
                  showDocumentDetails: phone,
                  onSave: () => taps.add('save'),
                  autoSave: ValueNotifier(true),
                  onAutoSaveChanged: (_) {},
                  darkPage: ValueNotifier(false),
                  onToggleDarkPage: () {},
                  wordCount: ValueNotifier(12),
                  onShare: phone ? () => taps.add('share') : null,
                  onDownload: () => taps.add('download'),
                  downloadLabel: downloadLabel,
                  onOtherFormats: () => taps.add('formats'),
                  onPrint: () => taps.add('print'),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    final phone = size == tap.narrowViewport;

    testWidgets('names the format, with Other formats under it ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      await open(tester, phone: phone);

      final download = find.byKey(const ValueKey('document_more_download'));
      final formats = find.byKey(
        const ValueKey('document_more_download_formats'),
      );
      final print = find.byKey(const ValueKey('document_more_print'));
      expect(find.text('Download as Word'), findsOneWidget);
      expect(find.text('Other formats…'), findsOneWidget);
      // A phone's sheet, which also carries the bar's rows, scrolls to them.
      await tester.ensureVisible(print);
      await tester.pumpAndSettle();
      // Right under Download, above Print, and all on screen.
      final downloadRect = tester.getRect(download);
      final formatsRect = tester.getRect(formats);
      final printRect = tester.getRect(print);
      expect(formatsRect.top, greaterThanOrEqualTo(downloadRect.bottom - 1));
      expect(printRect.top, greaterThanOrEqualTo(formatsRect.bottom - 1));
      expect(downloadRect.top, greaterThanOrEqualTo(0));
      expect(printRect.bottom, lessThanOrEqualTo(size.height));
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(formats);
      await tester.pumpAndSettle();
      expect(taps, ['formats']);
      // The sheet closes before the action runs.
      expect(formats, findsNothing);
    });
  }

  testWidgets('Download saves in the named format', (tester) async {
    await open(tester, phone: false, downloadLabel: 'Download as Plain text');
    await tester.tap(find.text('Download as Plain text'));
    await tester.pumpAndSettle();
    expect(taps, ['download']);
  });
}
