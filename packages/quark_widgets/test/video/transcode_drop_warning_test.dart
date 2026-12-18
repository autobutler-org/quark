import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Pre-conversion drop disclosure: plain headline, optional detail lines for
/// multiple drops or named tracks, kept summary, and clean wrapping on narrow
/// and wide viewports.
void main() {
  testBothViewports('renders single unlabeled drop without redundant bullets', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Padding(
        padding: EdgeInsets.all(16),
        child: TranscodeDropWarning(
          warning: "This version won't keep the subtitles.",
          keptSummary: 'It keeps the picture and sound as they are.',
          drops: [
            TranscodeDropItem(
              kind: 'subtitles',
              summary: 'subtitles',
              count: 1,
            ),
          ],
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('transcode_drop_warning')),
      findsOneWidget,
    );
    expect(find.text("This version won't keep the subtitles."), findsOneWidget);
    expect(find.byKey(const ValueKey('transcode_drop_kept')), findsOneWidget);
    expect(
      find.text('It keeps the picture and sound as they are.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('transcode_drop_item_subtitles')),
      findsNothing,
    );
  });

  testBothViewports('renders detail rows when track labels or multiple drops', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Padding(
        padding: EdgeInsets.all(16),
        child: TranscodeDropWarning(
          warning:
              "This version won't keep the 2 subtitle tracks, chapters, and "
              'video rotation.',
          keptSummary: 'It keeps the picture and sound as they are.',
          drops: [
            TranscodeDropItem(
              kind: 'subtitles',
              summary: '2 subtitle tracks',
              count: 2,
              labels: ['English', 'Spanish'],
            ),
            TranscodeDropItem(
              kind: 'chapters',
              summary: '8 chapters',
              count: 8,
            ),
            TranscodeDropItem(kind: 'rotation', summary: 'video rotation'),
          ],
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('transcode_drop_item_subtitles')),
      findsOneWidget,
    );
    expect(find.text('• 2 subtitle tracks (English, Spanish)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('transcode_drop_item_chapters')),
      findsOneWidget,
    );
    expect(find.text('• 8 chapters'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('transcode_drop_item_rotation')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('transcode_drop_kept')), findsOneWidget);
  });

  testWidgets('omits kept line when keptSummary is null or empty', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const TranscodeDropWarning(
        warning: "This version won't keep the chapters.",
      ),
      size: narrowViewport,
    );

    expect(find.text("This version won't keep the chapters."), findsOneWidget);
    expect(find.byKey(const ValueKey('transcode_drop_kept')), findsNothing);
  });
}
