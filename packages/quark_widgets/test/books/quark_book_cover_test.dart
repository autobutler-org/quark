import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A book's cover: the drawn placeholder, the image over it, the progress
/// bar, the finished check and the PDF badge.
void main() {
  Widget cover({
    double width = 150,
    String title = 'Pride and Prejudice',
    String author = 'Jane Austen',
    double progress = 0,
    bool finished = false,
    bool isPdf = false,
    bool isAudiobook = false,
    WidgetBuilder? coverBuilder,
  }) => Center(
    child: SizedBox(
      width: width,
      child: QuarkBookCover(
        title: title,
        author: author,
        progress: progress,
        finished: finished,
        isPdf: isPdf,
        isAudiobook: isAudiobook,
        coverBuilder: coverBuilder,
      ),
    ),
  );

  testBothViewports('a book with no cover shows its title and author', (
    tester,
    size,
  ) async {
    await pumpAt(tester, cover(), size: size);

    expect(
      find.byKey(const ValueKey('book_cover_placeholder')),
      findsOneWidget,
    );
    expect(find.text('Pride and Prejudice'), findsOneWidget);
    expect(find.text('Jane Austen'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_cover_progress')), findsNothing);
    expect(find.byKey(const ValueKey('book_cover_finished')), findsNothing);
    expect(find.byKey(const ValueKey('book_cover_pdf')), findsNothing);
    // A book's shape: 2 wide by 3 tall.
    expect(tester.getSize(find.byType(QuarkBookCover)), const Size(150, 225));
    expect(tester.takeException(), isNull);
  });

  testBothViewports('the image is drawn over the placeholder', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      cover(coverBuilder: (_) => const SizedBox(key: ValueKey('image'))),
      size: size,
    );

    // The placeholder stays under the image, so a failed image leaves it.
    expect(
      find.byKey(const ValueKey('book_cover_placeholder')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('image')), findsOneWidget);
  });

  testBothViewports('a started book shows a progress bar', (
    tester,
    size,
  ) async {
    await pumpAt(tester, cover(progress: 0.4), size: size);

    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const ValueKey('book_cover_progress')),
    );
    expect(bar.value, 0.4);
    expect(find.byKey(const ValueKey('book_cover_finished')), findsNothing);
  });

  testBothViewports('a finished book shows a check and no bar', (
    tester,
    size,
  ) async {
    await pumpAt(tester, cover(progress: 1, finished: true), size: size);

    expect(find.byKey(const ValueKey('book_cover_finished')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_cover_progress')), findsNothing);
  });

  testBothViewports('a PDF wears a badge', (tester, size) async {
    await pumpAt(tester, cover(isPdf: true), size: size);

    expect(find.byKey(const ValueKey('book_cover_pdf')), findsOneWidget);
    expect(find.text('PDF'), findsOneWidget);
  });

  testBothViewports('an audiobook wears an AUDIO badge', (tester, size) async {
    await pumpAt(tester, cover(isAudiobook: true), size: size);

    expect(find.byKey(const ValueKey('book_cover_audiobook')), findsOneWidget);
    expect(find.text('AUDIO'), findsOneWidget);
  });

  testBothViewports('a long title fits the cover', (tester, size) async {
    await pumpAt(
      tester,
      cover(title: 'A very long book title ' * 20, author: 'Someone ' * 20),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  testBothViewports('a small cover shows a glyph, and keeps the bar', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      cover(width: 44, progress: 0.5, isPdf: true),
      size: size,
    );

    expect(find.text('Pride and Prejudice'), findsNothing);
    expect(find.byKey(const ValueKey('book_cover_progress')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_cover_pdf')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the same title always gets the same color', (tester) async {
    const tokens = QuarkTokens.light;
    expect(
      QuarkBookCover.colorFor('Emma', tokens),
      QuarkBookCover.colorFor('Emma', tokens),
    );
    expect(tokens.eventColors, contains(QuarkBookCover.colorFor('', tokens)));
  });

  testWidgets('screen readers hear the title and author', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, cover());

    expect(
      find.bySemanticsLabel('Cover of Pride and Prejudice by Jane Austen'),
      findsOneWidget,
    );
    semantics.dispose();
  });
}
