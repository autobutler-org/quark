import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Builds the section with every row shown, logging each choice to [log].
Widget _full({
  List<Object>? log,
  BookReadingMode mode = BookReadingMode.paged,
  ReaderTapLayout tapLayout = ReaderTapLayout.standard,
  bool reducedMotion = false,
}) => SingleChildScrollView(
  child: Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderPageTurningControl(
      active: false,
      stopAtChapterEnd: false,
      wordsPerMinute: 250,
      mode: mode,
      onModeChanged: (v) => log?.add(v),
      animation: BookPageAnimation.fade,
      reducedMotion: reducedMotion,
      onAnimationChanged: (v) => log?.add(v),
      tapLayout: tapLayout,
      onTapLayoutChanged: (v) => log?.add(v),
      volumeKeysTurnPages: false,
      onVolumeKeysChanged: (v) => log?.add('volume $v'),
      keepScreenOn: true,
      onKeepScreenOnChanged: (v) => log?.add('awake $v'),
      rotationLock: ReaderRotationLock.followDevice,
      onRotationLockChanged: (v) => log?.add(v),
      onToggleAutoAdvance: () {},
      onStopAtChapterEndChanged: (_) {},
    ),
  ),
);

/// The "Page turning" section of the reader's Aa panel (#4864, #4915): Pages
/// or Scrolling, the page animation, tap areas with their drawing, volume
/// buttons, keeping the screen on, screen direction, and hands-free reading;
/// holds together at both viewports and large text scales.
void main() {
  testBothViewports('renders and fires callbacks at both viewports', (
    tester,
    size,
  ) async {
    var toggles = 0;
    final chapterEndChoices = <bool>[];
    await pumpAt(
      tester,
      Padding(
        padding: const EdgeInsets.all(24),
        child: QuarkReaderPageTurningControl(
          active: false,
          stopAtChapterEnd: false,
          wordsPerMinute: 250,
          onToggleAutoAdvance: () => toggles++,
          onStopAtChapterEndChanged: chapterEndChoices.add,
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Page turning'), findsOneWidget);
    expect(find.text('250 wpm'), findsOneWidget);
    expect(find.text('Start auto page turn'), findsOneWidget);
    expect(find.text('Stop at chapter end'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader_auto_advance_toggle')));
    await tester.tap(find.byKey(const ValueKey('reader_stop_at_chapter_end')));
    await tester.pump();

    expect(toggles, 1);
    expect(chapterEndChoices, [true]);
  });

  testWidgets('adapts button copy for active state and scrolling mode', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkReaderPageTurningControl(
        active: true,
        stopAtChapterEnd: true,
        mode: BookReadingMode.paged,
        onToggleAutoAdvance: () {},
        onStopAtChapterEndChanged: (_) {},
      ),
    );
    expect(find.text('Stop auto page turn'), findsOneWidget);

    await pumpAt(
      tester,
      QuarkReaderPageTurningControl(
        active: false,
        stopAtChapterEnd: false,
        mode: BookReadingMode.scrolling,
        onToggleAutoAdvance: () {},
        onStopAtChapterEndChanged: (_) {},
      ),
    );
    expect(find.text('Start auto-scroll'), findsOneWidget);

    await pumpAt(
      tester,
      QuarkReaderPageTurningControl(
        active: true,
        stopAtChapterEnd: false,
        mode: BookReadingMode.scrolling,
        onToggleAutoAdvance: () {},
        onStopAtChapterEndChanged: (_) {},
      ),
    );
    expect(find.text('Stop auto-scroll'), findsOneWidget);
  });

  testBothViewports('every choice reports back at both viewports', (
    tester,
    size,
  ) async {
    final log = <Object>[];
    await pumpAt(tester, _full(log: log), size: size);
    expect(tester.takeException(), isNull);

    for (final key in [
      'reader_mode_scrolling',
      'reader_page_animation_none',
      'reader_tap_layout_leftHanded',
      'reader_volume_keys',
      'reader_keep_screen_on',
      'reader_rotation_portrait',
    ]) {
      final finder = find.byKey(ValueKey(key));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }
    expect(log, [
      BookReadingMode.scrolling,
      BookPageAnimation.none,
      ReaderTapLayout.leftHanded,
      'volume true',
      'awake false',
      ReaderRotationLock.portrait,
    ]);
  });

  testWidgets('leaves out each row whose callback is missing', (tester) async {
    await pumpAt(
      tester,
      QuarkReaderPageTurningControl(
        active: false,
        stopAtChapterEnd: false,
        onToggleAutoAdvance: () {},
        onStopAtChapterEndChanged: (_) {},
      ),
    );
    for (final key in [
      'reader_mode_paged',
      'reader_page_animation_slide',
      'reader_tap_layout_standard',
      'reader_tap_diagram',
      'reader_volume_keys',
      'reader_keep_screen_on',
      'reader_rotation_followDevice',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
  });

  testWidgets('scrolling hides the choices that only pages have', (
    tester,
  ) async {
    await pumpAt(tester, _full(mode: BookReadingMode.scrolling));
    expect(find.byKey(const ValueKey('reader_mode_scrolling')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader_keep_screen_on')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader_rotation_followDevice')),
      findsOneWidget,
    );
    for (final key in [
      'reader_page_animation_slide',
      'reader_tap_layout_standard',
      'reader_tap_diagram',
      'reader_volume_keys',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
  });

  testWidgets('under reduced motion the animation is None and says why', (
    tester,
  ) async {
    final log = <Object>[];
    await pumpAt(tester, _full(log: log, reducedMotion: true));
    final none = tester.widget<FilledButton>(
      find.byKey(const ValueKey('reader_page_animation_none')),
    );
    expect(none.onPressed, isNull);
    expect(
      find.byKey(const ValueKey('reader_page_animation_reduced_note')),
      findsOneWidget,
    );
    final slide = find.byKey(const ValueKey('reader_page_animation_slide'));
    await tester.ensureVisible(slide);
    await tester.tap(slide);
    expect(log, isEmpty);
  });

  group('the tap area drawing', () {
    const expected = {
      ReaderTapLayout.standard: ['Back', 'Menu', 'Next'],
      ReaderTapLayout.forwardAnywhere: ['Next', 'Menu', 'Next'],
      ReaderTapLayout.leftHanded: ['Next', 'Menu', 'Back'],
    };
    for (final MapEntry(key: layout, value: labels) in expected.entries) {
      testWidgets('shows ${layout.name}', (tester) async {
        await pumpAt(tester, _full(tapLayout: layout));
        for (final (index, id) in ['left', 'center', 'right'].indexed) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey('reader_tap_diagram_$id')),
              matching: find.text(labels[index]),
            ),
            findsOneWidget,
            reason: '$id of ${layout.name}',
          );
        }
        expect(
          find.byKey(const ValueKey('reader_tap_back_hint')),
          layout == ReaderTapLayout.forwardAnywhere
              ? findsOneWidget
              : findsNothing,
        );
      });
    }
  });

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(tester, _full(), size: size);
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together at large text scales', (tester, size) async {
    await pumpAt(tester, _full(), size: size);
    await expectHoldsTogether(tester, size);
  });
}
