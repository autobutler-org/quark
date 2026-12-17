import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests for [QuarkPresentationView]: responsive thumbnail strip, navigation
/// controls, speaker notes panel, dismissible warnings notice, swipe and
/// keyboard navigation, and loading/error/empty states.
void main() {
  Widget fakeSlide(BuildContext context, int index) => ColoredBox(
    color: QuarkTokens.of(context).card,
    child: Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text('Slide content ${index + 1}'),
      ),
    ),
  );

  testBothViewports(
    'shows the slide, counter and nav bar; thumbnail strip on wide only',
    (tester, size) async {
      await pumpAt(
        tester,
        QuarkPresentationView(
          slideCount: 4,
          currentIndex: 1,
          slideBuilder: fakeSlide,
          onSelectSlide: (_) {},
          onToggleNotes: () {},
        ),
        size: size,
      );

      expect(find.text('Slide content 2'), findsWidgets);
      expect(find.text('Slide 2 of 4'), findsOneWidget);
      expect(find.byKey(const ValueKey('presentation_prev')), findsOneWidget);
      expect(find.byKey(const ValueKey('presentation_next')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('presentation_notes_toggle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('presentation_thumbnail_strip')),
        size == wideViewport ? findsOneWidget : findsNothing,
      );
      await expectHoldsTogether(tester, size);
      await expectTapTargetGuidelines(tester);
    },
  );

  testBothViewports('shows warnings notice and speaker notes cleanly', (
    tester,
    size,
  ) async {
    var dismissed = false;
    var toggled = false;
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 3,
        currentIndex: 0,
        slideBuilder: fakeSlide,
        warningCount: 2,
        onDismissWarnings: () => dismissed = true,
        speakerNotes: 'Talk slowly on the first slide.',
        notesOpen: true,
        onToggleNotes: () => toggled = true,
        onSelectSlide: (_) {},
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('presentation_warnings_banner')),
      findsOneWidget,
    );
    expect(
      find.text('Some parts of this presentation could not be shown.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('presentation_notes_panel')),
      findsOneWidget,
    );
    expect(find.text('Talk slowly on the first slide.'), findsOneWidget);
    await expectHoldsTogether(tester, size);
    await expectTapTargetGuidelines(tester);

    await tester.tap(
      find.byKey(const ValueKey('presentation_warnings_dismiss')),
    );
    await tester.tap(find.byKey(const ValueKey('presentation_notes_close')));
    expect(dismissed, isTrue);
    expect(toggled, isTrue);
  });

  testTextScales('holds together at large text scales', (tester, size) async {
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 3,
        currentIndex: 0,
        slideBuilder: fakeSlide,
        warningCount: 1,
        onDismissWarnings: () {},
        speakerNotes: 'Remember to welcome everyone.',
        notesOpen: true,
        onToggleNotes: () {},
        onSelectSlide: (_) {},
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });

  testWidgets('singular warning notice uses singular wording', (tester) async {
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 2,
        currentIndex: 0,
        slideBuilder: fakeSlide,
        warningCount: 1,
        onDismissWarnings: () {},
      ),
    );
    expect(
      find.text('One part of this presentation could not be shown.'),
      findsOneWidget,
    );
  });

  testWidgets('hides warnings banner once dismissed', (tester) async {
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 2,
        currentIndex: 0,
        slideBuilder: fakeSlide,
        warningCount: 3,
        warningsDismissed: true,
        onDismissWarnings: () {},
      ),
    );
    expect(
      find.byKey(const ValueKey('presentation_warnings_banner')),
      findsNothing,
    );
  });

  testWidgets('empty speaker notes show a plain message', (tester) async {
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 2,
        currentIndex: 0,
        slideBuilder: fakeSlide,
        notesOpen: true,
        onToggleNotes: () {},
      ),
    );
    expect(find.text('No speaker notes for this slide.'), findsOneWidget);
  });

  testWidgets('previous, next and thumbnail taps call onSelectSlide', (
    tester,
  ) async {
    final selected = <int>[];
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 3,
        currentIndex: 1,
        slideBuilder: fakeSlide,
        onSelectSlide: selected.add,
      ),
      size: wideViewport,
    );

    await tester.tap(find.byKey(const ValueKey('presentation_prev')));
    await tester.tap(find.byKey(const ValueKey('presentation_next')));
    await tester.tap(find.byKey(const ValueKey('presentation_thumb_2')));

    expect(selected, [0, 2, 2]);
  });

  testWidgets('disables previous on first slide and next on last slide', (
    tester,
  ) async {
    final selected = <int>[];
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 2,
        currentIndex: 0,
        slideBuilder: fakeSlide,
        onSelectSlide: selected.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('presentation_prev')));
    expect(selected, isEmpty);

    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 2,
        currentIndex: 1,
        slideBuilder: fakeSlide,
        onSelectSlide: selected.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('presentation_next')));
    expect(selected, isEmpty);
  });

  testWidgets('swiping the stage steps forward and back', (tester) async {
    final selected = <int>[];
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 3,
        currentIndex: 1,
        slideBuilder: fakeSlide,
        onSelectSlide: selected.add,
      ),
      size: narrowViewport,
    );

    await tester.drag(
      find.byKey(const ValueKey('presentation_stage')),
      const Offset(-120, 0),
    );
    await tester.drag(
      find.byKey(const ValueKey('presentation_stage')),
      const Offset(120, 0),
    );

    expect(selected, [2, 0]);
  });

  testWidgets('keyboard arrow keys step when focused', (tester) async {
    final selected = <int>[];
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 3,
        currentIndex: 1,
        slideBuilder: fakeSlide,
        onSelectSlide: selected.add,
      ),
      size: wideViewport,
    );

    final focus = tester.widget<Focus>(
      find
          .descendant(
            of: find.byType(QuarkPresentationView),
            matching: find.byType(Focus),
          )
          .first,
    );
    final element = tester.element(
      find.byKey(const ValueKey('presentation_stage')),
    );
    FocusScope.of(element).requestFocus(Focus.of(element));
    expect(focus, isNotNull);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);

    expect(selected, [2, 0, 0, 2]);
  });

  testWidgets('thumbnail strip scrolls selected slide under reduced motion', (
    tester,
  ) async {
    reduceMotion(tester);
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 12,
        currentIndex: 0,
        slideBuilder: fakeSlide,
        onSelectSlide: (_) {},
      ),
      size: wideViewport,
    );
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 12,
        currentIndex: 1,
        slideBuilder: fakeSlide,
        onSelectSlide: (_) {},
      ),
      size: wideViewport,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders loading, error with retry, and empty states', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 0,
        currentIndex: 0,
        isLoading: true,
        slideBuilder: fakeSlide,
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    var retried = false;
    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 0,
        currentIndex: 0,
        error: "Couldn't open the presentation.",
        onRetry: () => retried = true,
        slideBuilder: fakeSlide,
      ),
    );
    expect(find.text("Couldn't open the presentation."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('presentation_view_retry')));
    expect(retried, isTrue);

    await pumpAt(
      tester,
      QuarkPresentationView(
        slideCount: 0,
        currentIndex: 0,
        slideBuilder: fakeSlide,
      ),
    );
    expect(find.text('This presentation has no slides.'), findsOneWidget);
  });
}
