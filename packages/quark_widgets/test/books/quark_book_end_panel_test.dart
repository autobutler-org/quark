import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// End-of-book panel (#4978): plain heading, optional Mark as finished action,
/// Back to Books action, and clean composition with QuarkBookNextUp.
void main() {
  final finishButton = find.byKey(const ValueKey('book_end_finish'));
  final backButton = find.byKey(const ValueKey('book_end_back'));

  testBothViewports(
    'renders both actions when unfinished and fires each once',
    (tester, size) async {
      final events = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookEndPanel(
            finished: false,
            onMarkFinished: () => events.add('finish'),
            onBackToBooks: () => events.add('back'),
          ),
        ),
        size: size,
      );

      expect(find.text("You've reached the end"), findsOneWidget);
      expect(find.text('Mark as finished'), findsOneWidget);
      expect(find.text('Back to Books'), findsOneWidget);
      expect(finishButton, findsOneWidget);
      expect(backButton, findsOneWidget);

      await tester.tap(finishButton);
      await tester.tap(backButton);
      expect(events, ['finish', 'back']);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('hides Mark as finished when already finished', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkBookEndPanel(
          finished: true,
          onMarkFinished: () => events.add('finish'),
          onBackToBooks: () => events.add('back'),
        ),
      ),
      size: size,
    );

    expect(find.text("You've reached the end"), findsOneWidget);
    expect(finishButton, findsNothing);
    expect(find.text('Mark as finished'), findsNothing);
    expect(backButton, findsOneWidget);

    await tester.tap(backButton);
    expect(events, ['back']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'composes cleanly with QuarkBookNextUp without duplicate heading',
    (tester, size) async {
      final events = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookEndPanel(
            finished: false,
            onMarkFinished: () => events.add('finish'),
            onBackToBooks: () => events.add('back'),
            nextUp: QuarkBookNextUp(
              next: const BookItem(
                id: 'b2',
                title: 'The Two Towers',
                author: 'J. R. R. Tolkien',
              ),
              series: 'The Lord of the Rings',
              showHeading: false,
              onOpen: (b) => events.add('next:${b.id}'),
            ),
          ),
        ),
        size: size,
      );

      expect(find.text("You've reached the end"), findsOneWidget);
      expect(find.text('The end'), findsNothing);
      expect(
        find.text('The next book in The Lord of the Rings is ready.'),
        findsOneWidget,
      );
      expect(find.text('Next: The Two Towers'), findsOneWidget);
      expect(finishButton, findsOneWidget);
      expect(backButton, findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('book_next_b2')));
      await tester.tap(finishButton);
      await tester.tap(backButton);
      expect(events, ['next:b2', 'finish', 'back']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('disables buttons when callbacks are omitted', (tester) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(child: QuarkBookEndPanel(finished: false)),
    );

    expect(tester.widget<ButtonStyleButton>(finishButton).onPressed, isNull);
    expect(tester.widget<ButtonStyleButton>(backButton).onPressed, isNull);
  });

  testWidgets('shows a QuarkLoader and disables finish while marking', (
    tester,
  ) async {
    var tapped = 0;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkBookEndPanel(
          finished: false,
          isMarkingFinished: true,
          onMarkFinished: () => tapped++,
          onBackToBooks: () {},
        ),
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(finishButton).onPressed, isNull);
    await tester.tap(finishButton);
    expect(tapped, 0);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from the tokens', (tester) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookEndPanel(
            finished: false,
            onMarkFinished: () {},
            onBackToBooks: () {},
          ),
        ),
        brightness: brightness,
      );

      expect(tester.takeException(), isNull);
      final heading = tester.widget<Text>(find.text("You've reached the end"));
      expect(heading.style?.color, tokens.foreground);
      final divider = tester.widget<Divider>(find.byType(Divider));
      expect(divider.color, tokens.border);
    });
  }
}
