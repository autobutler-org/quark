import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Recording a voice message in the composer (#5837): the microphone in
/// Send's place, the bar while it records, and the hold gesture.
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));
  final mic = key('message_composer_record');
  final send = key('message_composer_send');
  final discard = key('message_composer_record_discard');
  final bar = key('message_composer_recording');
  final field = key('message_composer_field');

  /// A composer whose caller records as a controller would, [events] being
  /// what it was asked for. [recorded] is how long a recording has run.
  Future<List<String>> pumpComposer(
    WidgetTester tester, {
    Size size = wideViewport,
    Duration recorded = const Duration(seconds: 5),
    Set<ChatPermission>? permissions,
    ChatAttachmentItem? attachment,
    DateTime? slowModeUntil,
    bool starts = true,
  }) async {
    final events = <String>[];
    ChatVoiceRecordingItem? recording;
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: StatefulBuilder(
          builder: (context, setState) => QuarkMessageComposer(
            onSend: (text) => events.add('text $text'),
            onAttach: () {},
            permissions: permissions,
            attachment: attachment,
            slowModeUntil: slowModeUntil,
            recording: recording,
            onStartRecording: () {
              events.add('start');
              if (!starts) return;
              setState(
                () => recording = ChatVoiceRecordingItem(
                  elapsed: recorded,
                  level: 0.5,
                ),
              );
            },
            onSendRecording: () {
              events.add('send');
              setState(() => recording = null);
            },
            onDiscardRecording: () {
              events.add('discard');
              setState(() => recording = null);
            },
          ),
        ),
      ),
      size: size,
    );
    return events;
  }

  Future<TestGesture> hold(WidgetTester tester) async {
    final finger = await tester.startGesture(tester.getCenter(mic));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    return finger;
  }

  testWidgets('the microphone is there only while the field is empty', (
    tester,
  ) async {
    await pumpComposer(tester);
    expect(mic, findsOneWidget);
    expect(send, findsNothing);

    await tester.enterText(field, 'hi');
    await tester.pump();
    expect(mic, findsNothing);
    expect(send, findsOneWidget);

    await tester.enterText(field, '');
    await tester.pump();
    expect(mic, findsOneWidget);
  });

  testWidgets('a waiting file brings Send back', (tester) async {
    await pumpComposer(
      tester,
      attachment: const ChatAttachmentItem(
        id: 'staged',
        name: 'a.txt',
        mime: 'text/plain',
        size: 1,
        kind: ChatAttachmentKind.file,
      ),
    );
    expect(mic, findsNothing);
    expect(send, findsOneWidget);
  });

  testWidgets('there is no microphone without attach files, or while slow '
      'mode waits', (tester) async {
    await pumpComposer(
      tester,
      permissions: {ChatPermission.readMessages, ChatPermission.sendMessages},
    );
    expect(mic, findsNothing);

    await pumpComposer(
      tester,
      slowModeUntil: DateTime.now().add(const Duration(minutes: 1)),
    );
    expect(mic, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testBothViewports('a tap records hands-free, then Send sends', (
    tester,
    size,
  ) async {
    final events = await pumpComposer(tester, size: size);
    await tester.tap(mic);
    await tester.pumpAndSettle();

    expect(bar, findsOneWidget);
    expect(field, findsNothing);
    expect(find.text('0:05'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(key('message_composer_record_level'))
          .value,
      0.5,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(events, ['start', 'send']);
    expect(bar, findsNothing);
    expect(field, findsOneWidget);
  });

  testWidgets('Discard throws a hands-free recording away', (tester) async {
    final events = await pumpComposer(tester);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    await tester.tap(discard);
    await tester.pumpAndSettle();
    expect(events, ['start', 'discard']);
  });

  testBothViewports('letting go sends', (tester, size) async {
    final events = await pumpComposer(tester, size: size);
    final finger = await hold(tester);
    expect(events, ['start']);
    expect(bar, findsOneWidget);
    expect(discard, findsNothing);
    expect(tester.takeException(), isNull);

    await finger.up();
    await tester.pumpAndSettle();
    expect(events, ['start', 'send']);
  });

  testWidgets('sliding away cancels, and letting go after sends nothing', (
    tester,
  ) async {
    final events = await pumpComposer(tester);
    final finger = await hold(tester);
    await finger.moveBy(const Offset(-40, 0));
    await tester.pump();
    expect(events, ['start']);
    await finger.moveBy(const Offset(-60, 0));
    await tester.pump();
    expect(events, ['start', 'discard']);
    await finger.up();
    await tester.pumpAndSettle();
    expect(events, ['start', 'discard']);
  });

  testWidgets('sliding up keeps recording after the finger lifts', (
    tester,
  ) async {
    final events = await pumpComposer(tester);
    final finger = await hold(tester);
    await finger.moveBy(const Offset(0, -80));
    await tester.pump();
    await finger.up();
    await tester.pumpAndSettle();

    expect(events, ['start']);
    expect(bar, findsOneWidget);
    expect(discard, findsOneWidget);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(events, ['start', 'send']);
  });

  testWidgets('a slow tap carries on hands-free', (tester) async {
    final events = await pumpComposer(
      tester,
      recorded: const Duration(milliseconds: 80),
    );
    final finger = await hold(tester);
    await finger.up();
    await tester.pumpAndSettle();
    expect(events, ['start']);
    expect(discard, findsOneWidget);
  });

  testWidgets('a touch the system takes away carries on hands-free', (
    tester,
  ) async {
    final events = await pumpComposer(tester);
    final finger = await hold(tester);
    await finger.cancel();
    await tester.pumpAndSettle();
    expect(events, ['start']);
    expect(discard, findsOneWidget);
  });

  testWidgets('a hold that never starts leaves the microphone', (tester) async {
    final events = await pumpComposer(tester, starts: false);
    final finger = await hold(tester);
    await finger.up();
    await tester.pumpAndSettle();
    expect(events, ['start']);
    expect(mic, findsOneWidget);
  });

  testWidgets('a keyboard records, sends and discards', (tester) async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    final events = await pumpComposer(tester);
    await tester.tap(field);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(events, ['start']);

    // Focus is on Send already.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(events, ['start', 'send']);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(events, ['start', 'send', 'start', 'discard']);
  });

  testWidgets('a screen reader finds each step by name', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpComposer(tester);
    expect(
      tester.getSemantics(mic),
      isSemantics(
        isButton: true,
        hasTapAction: true,
        tooltip: 'Record a voice message',
      ),
    );
    await tester.tap(mic);
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Recording'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Recorded so far')),
      isSemantics(value: '5 seconds'),
    );
    expect(
      tester.getSemantics(send),
      isSemantics(isButton: true, hasTapAction: true, tooltip: 'Send'),
    );
    expect(discard, findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Discard')), findsWidgets);
    semantics.dispose();
  });
}
