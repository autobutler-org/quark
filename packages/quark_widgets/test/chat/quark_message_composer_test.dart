import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// The field messages are written in (#2420, #3256): the send button sends
/// everywhere, a hardware Enter sends and Shift+Enter inserts a newline on
/// every platform, a blank message never sends, and a user who may not write
/// sees why instead of a field.
void main() {
  const field = ValueKey('message_composer_field');
  const send = ValueKey('message_composer_send');

  testBothViewports('sends the trimmed text from the button and clears', (
    tester,
    size,
  ) async {
    final sent = <String>[];
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkMessageComposer(onSend: sent.add),
      ),
      size: size,
    );

    await tester.enterText(find.byKey(field), '  hello there  ');
    await tester.pump();
    await tester.tap(find.byKey(send));
    await tester.pump();

    expect(sent, ['hello there']);
    expect(find.text('hello there'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // #4232: a rounded field one touch target tall, with 16 px text a phone's browser
  // does not zoom into, beside a send button as tall.
  testBothViewports('a rounded field one touch target tall with 16 px text', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkMessageComposer(onSend: (_) {}),
      ),
      size: size,
    );

    final box = find.descendant(
      of: find.byKey(field),
      matching: find.byType(InputDecorator),
    );
    expect(tester.getSize(box).height, QuarkMessageComposer.fieldHeight);
    final text = tester.widget<EditableText>(find.byType(EditableText));
    expect(text.style.fontSize, 16);
    final decoration = tester.widget<InputDecorator>(box).decoration;
    expect(
      (decoration.enabledBorder! as OutlineInputBorder).borderRadius,
      BorderRadius.circular(QuarkMessageComposer.fieldHeight / 2),
    );
    expect(
      tester.getSize(find.byKey(send)).height,
      greaterThanOrEqualTo(QuarkMessageComposer.fieldHeight),
    );
    expect(tester.takeException(), isNull);
  });

  // #3254: a channel switch builds a new composer. It has to show the draft
  // it was given, and report edits so the caller can keep them.
  testBothViewports('shows a restored draft and reports edits', (
    tester,
    size,
  ) async {
    final edits = <String>[];
    await pumpAt(
      tester,
      QuarkMessageComposer(
        initialText: 'draft',
        onChanged: edits.add,
        onSend: (_) {},
      ),
      size: size,
    );

    expect(
      tester.widget<TextField>(find.byKey(field)).controller!.text,
      'draft',
    );
    expect(edits, isEmpty);

    await tester.enterText(find.byKey(field), 'draft plus');
    await tester.pump();
    expect(edits, ['draft plus']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('sending a restored draft clears it and reports empty', (
    tester,
    size,
  ) async {
    final edits = <String>[];
    final sent = <String>[];
    await pumpAt(
      tester,
      QuarkMessageComposer(
        initialText: 'hello',
        onChanged: edits.add,
        onSend: sent.add,
      ),
      size: size,
    );

    await tester.tap(find.byKey(send));
    await tester.pump();
    expect(sent, ['hello']);
    expect(edits, ['']);
    expect(
      tester.widget<TextField>(find.byKey(field)).controller!.text,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('never sends a blank message', (tester) async {
    final sent = <String>[];
    await pumpAt(tester, QuarkMessageComposer(onSend: sent.add));

    expect(tester.widget<IconButton>(find.byKey(send)).onPressed, isNull);
    await tester.enterText(find.byKey(field), '   ');
    await tester.pump();
    expect(tester.widget<IconButton>(find.byKey(send)).onPressed, isNull);
    expect(sent, isEmpty);
  });

  // #3256: hardware Enter sends on a phone as well as a desktop.
  // Shift+Enter inserts a newline. The on-screen keyboard shows Send.
  for (final platform in const [TargetPlatform.macOS, TargetPlatform.android]) {
    final where = platform == TargetPlatform.macOS ? 'desktop' : 'phone';

    testWidgets('a hardware Enter sends on a $where', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final sent = <String>[];
      await pumpAt(tester, QuarkMessageComposer(onSend: sent.add));

      await tester.enterText(find.byKey(field), 'hi');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(sent, ['hi']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Shift+Enter inserts a newline on a $where', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final sent = <String>[];
      await pumpAt(tester, QuarkMessageComposer(onSend: sent.add));

      await tester.enterText(find.byKey(field), 'hi');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(sent, isEmpty);
      final controller = tester
          .widget<TextField>(find.byKey(field))
          .controller!;
      expect(controller.text, 'hi\n');
      expect(controller.selection, const TextSelection.collapsed(offset: 3));
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('the on-screen keyboard shows Send and sends', (tester) async {
    final sent = <String>[];
    await pumpAt(tester, QuarkMessageComposer(onSend: sent.add));

    expect(
      tester.widget<TextField>(find.byKey(field)).textInputAction,
      TextInputAction.send,
    );
    await tester.showKeyboard(find.byKey(field));
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'hi',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();

    expect(sent, ['hi']);
  });

  testWidgets('Enter confirms an input method, it does not send', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final sent = <String>[];
    await pumpAt(tester, QuarkMessageComposer(onSend: sent.add));

    await tester.showKeyboard(find.byKey(field));
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'nihon',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, isEmpty);

    // Once the composition is confirmed, Enter sends.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'nihon',
        selection: TextSelection.collapsed(offset: 5),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, ['nihon']);
    debugDefaultTargetPlatformOverride = null;
  });

  // Each composer shows its reason in place of the field, or the field
  // itself when nothing stops the account from writing.
  for (final (label, composer, reason, notShown) in [
    (
      'shows why instead of a field when writing is off',
      QuarkMessageComposer(
        onSend: (_) {},
        disabledReason: 'You can read this channel but not write in it',
      ),
      'You can read this channel but not write in it',
      const <String>[],
    ),
    (
      'a viewer sees why they cannot send, not a field',
      QuarkMessageComposer(
        onSend: (_) {},
        permissions: ChatPermissionPreset.viewer.permissions,
        isWaitingForKey: true,
      ),
      QuarkMessageComposer.noSendReason,
      [QuarkMessageComposer.waitingForKeyReason],
    ),
    (
      'a member waiting for the key sees a different reason',
      QuarkMessageComposer(
        onSend: (_) {},
        permissions: ChatPermissionPreset.member.permissions,
        isWaitingForKey: true,
      ),
      QuarkMessageComposer.waitingForKeyReason,
      [QuarkMessageComposer.noSendReason],
    ),
    (
      'a delegated manager is told they are not a member',
      QuarkMessageComposer(
        onSend: (_) {},
        permissions: const {ChatPermission.manageMembers},
        isWaitingForKey: true,
      ),
      QuarkMessageComposer.notMemberReason,
      [QuarkMessageComposer.waitingForKeyReason],
    ),
    (
      'a member with the full set gets the field',
      QuarkMessageComposer(
        onSend: (_) {},
        permissions: ChatPermissionPreset.owner.permissions,
      ),
      null,
      const <String>[],
    ),
  ]) {
    testWidgets(label, (tester) async {
      await pumpAt(tester, composer);

      final disabled = find.byKey(const ValueKey('message_composer_disabled'));
      if (reason == null) {
        expect(find.byKey(field), findsOneWidget);
        expect(disabled, findsNothing);
        return;
      }
      expect(disabled, findsOneWidget);
      expect(find.text(reason), findsOneWidget);
      for (final text in notShown) {
        expect(find.text(text), findsNothing);
      }
      expect(find.byKey(field), findsNothing);
      expect(find.byKey(send), findsNothing);
      expect(
        find.byKey(const ValueKey('message_composer_emoji')),
        findsNothing,
      );
    });
  }

  testBothViewports('survives a long unbroken word', (tester, size) async {
    await pumpAt(tester, QuarkMessageComposer(onSend: (_) {}), size: size);
    await tester.enterText(find.byKey(field), 'x' * 2000);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  // #2502: Enter on a blank message did nothing, with nothing to say why.
  testWidgets('Enter on a blank message says what is missing', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final sent = <String>[];
    await pumpAt(tester, QuarkMessageComposer(onSend: sent.add));

    expect(
      tester.widget<IconButton>(find.byKey(send)).tooltip,
      QuarkMessageComposer.blankHint,
    );
    await tester.enterText(find.byKey(field), '   ');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(sent, isEmpty);
    expect(find.byKey(const ValueKey('message_composer_hint')), findsOne);
    expect(find.text(QuarkMessageComposer.blankHint), findsOne);

    await tester.enterText(find.byKey(field), 'hi');
    await tester.pump();
    expect(find.byKey(const ValueKey('message_composer_hint')), findsNothing);
    expect(tester.widget<IconButton>(find.byKey(send)).tooltip, 'Send');
    debugDefaultTargetPlatformOverride = null;
  });

  // #2503: a message of any length went out with no word about a limit.
  testBothViewports('counts down near maxLength and refuses past it', (
    tester,
    size,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const counter = ValueKey('message_composer_counter');
    final sent = <String>[];
    await pumpAt(
      tester,
      QuarkMessageComposer(onSend: sent.add, maxLength: 100),
      size: size,
    );

    await tester.enterText(find.byKey(field), 'x' * 50);
    await tester.pump();
    expect(find.byKey(counter), findsNothing);

    await tester.enterText(find.byKey(field), 'x' * 95);
    await tester.pump();
    expect(find.byKey(counter), findsOne);
    expect(find.text('5 characters left'), findsOne);

    await tester.enterText(find.byKey(field), 'x' * 103);
    await tester.pump();
    expect(find.text(QuarkMessageComposer.overLimitText(3)), findsOne);
    expect(find.byKey(counter), findsNothing);
    expect(tester.widget<IconButton>(find.byKey(send)).onPressed, isNull);
    expect(
      tester.widget<IconButton>(find.byKey(send)).tooltip,
      QuarkMessageComposer.tooLongText,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.byKey(field), findsOne, reason: 'the draft is kept');

    await tester.enterText(find.byKey(field), 'x' * 100);
    await tester.pump();
    await tester.tap(find.byKey(send));
    await tester.pump();
    expect(sent, ['x' * 100]);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  // #2623: typing @ suggests the members, and picking one writes the mention.
  group('mentions', () {
    const names = ['ada', 'ann', 'bob'];
    const suggestions = ValueKey('mention_suggestions');

    testBothViewports('typing @ suggests the names that match', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(onSend: (_) {}, mentionNames: names),
        ),
        size: size,
      );
      expect(find.byKey(suggestions), findsNothing);

      await tester.enterText(find.byKey(field), 'hi @a');
      await tester.pump();
      expect(find.byKey(const ValueKey('mention_suggestion_ada')), findsOne);
      expect(find.byKey(const ValueKey('mention_suggestion_ann')), findsOne);
      expect(
        find.byKey(const ValueKey('mention_suggestion_bob')),
        findsNothing,
      );

      await tester.enterText(find.byKey(field), 'hi @zed');
      await tester.pump();
      expect(find.byKey(suggestions), findsNothing);

      await tester.enterText(find.byKey(field), 'mail a@a');
      await tester.pump();
      expect(find.byKey(suggestions), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // #4293: everyone is offered first, and only to a holder of
    // mention_everyone.
    testBothViewports('offers everyone first with mention_everyone', (
      tester,
      size,
    ) async {
      final sent = <String>[];
      Future<void> pump(Set<ChatPermission> permissions) => pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(
            key: ValueKey(permissions.length),
            onSend: sent.add,
            mentionNames: names,
            permissions: permissions,
          ),
        ),
        size: size,
      );
      const everyone = ValueKey('mention_suggestion_everyone');
      const member = {ChatPermission.readMessages, ChatPermission.sendMessages};

      await pump(member);
      await tester.enterText(find.byKey(field), 'hi @');
      await tester.pump();
      expect(find.byKey(suggestions), findsOne);
      expect(find.byKey(everyone), findsNothing);

      await pump({...member, ChatPermission.mentionEveryone});
      await tester.enterText(find.byKey(field), 'hi @');
      await tester.pump();
      final top = tester.getTopLeft(find.byKey(everyone)).dy;
      for (final name in names) {
        final row = find.byKey(ValueKey('mention_suggestion_$name'));
        expect(tester.getTopLeft(row).dy, greaterThan(top), reason: name);
      }

      await tester.tap(find.byKey(everyone));
      await tester.pump();
      await tester.tap(find.byKey(send));
      await tester.pump();
      expect(sent, ['hi @everyone']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap writes the mention and sends it as text', (
      tester,
    ) async {
      final sent = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(onSend: sent.add, mentionNames: names),
        ),
      );

      await tester.enterText(find.byKey(field), 'hi @b');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('mention_suggestion_bob')));
      await tester.pump();

      final text = tester.widget<TextField>(find.byKey(field)).controller!;
      expect(text.text, 'hi @bob ');
      expect(text.selection, const TextSelection.collapsed(offset: 8));
      expect(find.byKey(suggestions), findsNothing);

      await tester.tap(find.byKey(send));
      await tester.pump();
      expect(sent, ['hi @bob']);
    });

    testWidgets('the keyboard moves, picks and closes', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final sent = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(onSend: sent.add, mentionNames: names),
        ),
      );
      String highlighted() => tester
          .widget<QuarkMentionSuggestions>(find.byType(QuarkMentionSuggestions))
          .highlighted!;
      final text = tester.widget<TextField>(find.byKey(field)).controller!;

      await tester.enterText(find.byKey(field), '@a');
      await tester.pump();
      expect(highlighted(), 'ada');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(highlighted(), 'ann');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(highlighted(), 'ada', reason: 'wraps');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(highlighted(), 'ann');

      // Enter picks rather than sends while the list is open.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(text.text, '@ann ');
      expect(sent, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sent, ['@ann']);

      await tester.enterText(find.byKey(field), '@b');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(text.text, '@bob ');

      // Escape closes the list for that @, and Enter sends again.
      await tester.enterText(find.byKey(field), '@a');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(suggestions), findsNothing);
      await tester.enterText(find.byKey(field), '@an');
      await tester.pump();
      expect(find.byKey(suggestions), findsNothing);
      await tester.enterText(find.byKey(field), 'x @a');
      await tester.pump();
      expect(find.byKey(suggestions), findsOne, reason: 'another @');
      debugDefaultTargetPlatformOverride = null;
    });

    testBothViewports('a mention that names a member is drawn apart', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        QuarkMessageComposer(onSend: (_) {}, mentionNames: names),
        size: size,
      );
      List<String> styled() {
        final context = tester.element(find.byKey(field));
        final span = tester
            .widget<TextField>(find.byKey(field))
            .controller!
            .buildTextSpan(context: context, withComposing: false);
        return [
          for (final child in span.children ?? const <InlineSpan>[])
            if (child is TextSpan && child.style?.backgroundColor != null)
              child.text!,
        ];
      }

      await tester.enterText(find.byKey(field), 'hi @bob and @carol');
      await tester.pump();
      expect(styled(), ['@bob']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no names suggests nothing', (tester) async {
      await pumpAt(tester, QuarkMessageComposer(onSend: (_) {}));

      await tester.enterText(find.byKey(field), '@a');
      await tester.pump();
      expect(find.byKey(suggestions), findsNothing);
    });
  });

  const attach = ValueKey('message_composer_attach');

  testWidgets('the attach button fires onAttach', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await pumpAt(
      tester,
      QuarkMessageComposer(onSend: (_) {}, onAttach: () => taps++),
    );

    expect(find.byTooltip('Attach'), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(attach)),
      isSemantics(tooltip: 'Attach', isButton: true),
    );
    expect(
      find.descendant(
        of: find.byKey(attach),
        matching: find.byIcon(QuarkIcons.attach_file),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(attach));
    await tester.pump();
    expect(taps, 1);
    semantics.dispose();
  });

  testWidgets('with only onAttach, the attach button opens no menu', (
    tester,
  ) async {
    var taps = 0;
    await pumpAt(
      tester,
      QuarkMessageComposer(onSend: (_) {}, onAttach: () => taps++),
    );

    await tester.tap(find.byKey(attach));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(
      find.byKey(const ValueKey('message_composer_attach_file')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('message_composer_attach_media')),
      findsNothing,
    );
  });

  group('with onAttachMedia', () {
    const file = ValueKey('message_composer_attach_file');
    const media = ValueKey('message_composer_attach_media');

    testBothViewports('the attach button offers File and Photo or video', (
      tester,
      size,
    ) async {
      final calls = <String>[];
      await pumpAt(
        tester,
        QuarkMessageComposer(
          onSend: (_) {},
          onAttach: () => calls.add('file'),
          onAttachMedia: () => calls.add('media'),
        ),
        size: size,
      );

      expect(find.byKey(file), findsNothing);
      await tester.tap(find.byKey(attach));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.byKey(file), findsOneWidget);
      expect(find.byKey(media), findsOneWidget);
      expect(find.text('File'), findsOneWidget);
      expect(find.text('Photo or video'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(media));
      await tester.pumpAndSettle();
      expect(calls, ['media']);
      expect(find.byKey(media), findsNothing);

      await tester.tap(find.byKey(attach));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(file));
      await tester.pumpAndSettle();
      expect(calls, ['media', 'file']);
    });

    testWidgets('without onAttach there is no attach button', (tester) async {
      await pumpAt(
        tester,
        QuarkMessageComposer(onSend: (_) {}, onAttachMedia: () {}),
      );

      expect(find.byKey(attach), findsNothing);
    });
  });

  testBothViewports('the attach button fits beside the field', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkMessageComposer(
        onSend: (_) {},
        onAttach: () {},
        permissions: ChatPermissionPreset.member.permissions,
      ),
      size: size,
    );

    expect(find.byKey(attach), findsOneWidget);
    expect(find.byKey(field), findsOneWidget);
    expect(tester.takeException(), isNull);
    final attachBox = tester.getRect(find.byKey(attach));
    final fieldBox = tester.getRect(find.byKey(field));
    expect((attachBox.bottom - fieldBox.bottom).abs(), lessThan(1));
  });

  testWidgets('the attach button is absent without attachFiles', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkMessageComposer(
        onSend: (_) {},
        onAttach: () {},
        permissions: const {
          ChatPermission.readMessages,
          ChatPermission.sendMessages,
        },
      ),
    );

    expect(find.byKey(attach), findsNothing);
    expect(find.byKey(field), findsOneWidget);
    expect(find.byKey(send), findsOneWidget);
  });

  testWidgets('the attach button is absent when onAttach is null', (
    tester,
  ) async {
    await pumpAt(tester, QuarkMessageComposer(onSend: (_) {}));

    expect(find.byKey(attach), findsNothing);
  });

  testWidgets('sending keeps the keyboard up, even when a tap outside a field '
      'closes it (#4051)', (tester) async {
    await pumpAt(
      tester,
      // The app closes the keyboard on any tap outside a field; a mouse tap
      // does that by default, so the send button has to count as inside.
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkMessageComposer(onSend: (_) {}),
      ),
    );
    await tester.enterText(find.byKey(field), 'hello');
    await tester.pump();
    final focus = tester.widget<TextField>(find.byKey(field)).focusNode!;
    final lost = <bool>[];
    void listener() {
      if (!focus.hasFocus) lost.add(true);
    }

    focus.addListener(listener);
    addTearDown(() => focus.removeListener(listener));

    await tester.tap(find.byKey(send), kind: PointerDeviceKind.mouse);
    await tester.pump();

    expect(lost, isEmpty);
    expect(focus.hasFocus, isTrue);
  });

  group('also send to channel (#4350)', () {
    const box = ValueKey('message_composer_also_channel');

    testBothViewports('is left out unless the caller offers it', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        QuarkMessageComposer(onSend: (_) {}, onAttach: () {}),
        size: size,
      );

      expect(find.byKey(box), findsNothing);
      expect(find.text(QuarkMessageComposer.alsoToChannelLabel), findsNothing);
    });

    testBothViewports('shows the caller\'s value and reports a tick', (
      tester,
      size,
    ) async {
      final changes = <bool>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(
            onSend: (_) {},
            alsoToChannel: false,
            onAlsoToChannelChanged: changes.add,
          ),
        ),
        size: size,
      );

      expect(
        find.text(QuarkMessageComposer.alsoToChannelLabel),
        findsOneWidget,
      );
      expect(tester.widget<CheckboxListTile>(find.byKey(box)).value, isFalse);
      await tester.tap(find.byKey(box));
      await tester.pump();

      expect(changes, [true]);
      // The value is the caller's: nothing changes until it passes a new one.
      expect(tester.widget<CheckboxListTile>(find.byKey(box)).value, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  // #4434: slow mode holds a send back and counts down instead of failing.
  group('slow mode', () {
    testBothViewports('counts down, keeps the draft, then sends', (
      tester,
      size,
    ) async {
      final sent = <String>[];
      var clock = DateTime.utc(2026, 1, 1, 12);
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(
            onSend: sent.add,
            slowModeUntil: clock.add(const Duration(seconds: 65)),
            now: () => clock,
          ),
        ),
        size: size,
      );
      const countdown = ValueKey('message_composer_slow_mode');
      String shown() => tester.widget<Text>(find.byKey(countdown)).data!;

      expect(shown(), 'Slow mode is on. You can send again in 1m 05s.');
      await tester.enterText(find.byKey(field), 'hello');
      await tester.pump();
      expect(tester.widget<IconButton>(find.byKey(send)).onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sent, isEmpty);
      expect(find.text('hello'), findsOneWidget);

      clock = clock.add(const Duration(seconds: 60));
      await tester.pump(const Duration(seconds: 1));
      expect(shown(), 'Slow mode is on. You can send again in 5s.');

      clock = clock.add(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(countdown), findsNothing);
      await tester.tap(find.byKey(send));
      await tester.pump();
      expect(sent, ['hello']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a time already past changes nothing', (tester) async {
      await pumpAt(
        tester,
        QuarkMessageComposer(
          onSend: (_) {},
          slowModeUntil: DateTime.utc(2026),
          now: () => DateTime.utc(2026, 1, 2),
        ),
      );

      expect(
        find.byKey(const ValueKey('message_composer_slow_mode')),
        findsNothing,
      );
    });

    test('the countdown reads in seconds, minutes or hours', () {
      String wait(int seconds) =>
          QuarkMessageComposer.slowModeText(Duration(seconds: seconds));
      expect(wait(42), 'Slow mode is on. You can send again in 42s.');
      expect(wait(300), 'Slow mode is on. You can send again in 5m 00s.');
      expect(wait(3720), 'Slow mode is on. You can send again in 1h 02m.');
      expect(
        QuarkMessageComposer.slowModeText(const Duration(milliseconds: 100)),
        'Slow mode is on. You can send again in 1s.',
      );
    });
  });

  // #4637: the composer reports the first web address, never fetches it,
  // and draws the caller's preview with an x.
  testBothViewports('reports the first address and draws its preview', (
    tester,
    size,
  ) async {
    final links = <Uri?>[];
    var removed = 0;
    Future<void> pump({ChatLinkPreviewItem? preview}) => pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkMessageComposer(
          onSend: (_) {},
          onLinkChanged: links.add,
          linkPreview: preview,
          onRemoveLinkPreview: () => removed++,
        ),
      ),
      size: size,
    );
    await pump();

    await tester.enterText(find.byKey(field), 'look www.example.com');
    await tester.pump();
    await tester.enterText(
      find.byKey(field),
      'look www.example.com and https://other.example',
    );
    await tester.pump();
    expect(links, [Uri.parse('https://www.example.com')]);

    await pump(
      preview: ChatLinkPreviewItem(
        url: Uri.parse('https://www.example.com'),
        title: 'Example',
      ),
    );
    expect(find.text('Example'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('link_preview_remove_composer')),
    );
    expect(removed, 1);

    await tester.tap(find.byKey(send));
    await tester.pump();
    expect(links, [Uri.parse('https://www.example.com'), null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a restored draft reports its address after the first frame', (
    tester,
  ) async {
    final links = <Uri?>[];
    await pumpAt(
      tester,
      QuarkMessageComposer(
        initialText: 'see https://example.com/x',
        onSend: (_) {},
        onLinkChanged: links.add,
      ),
    );
    expect(links, [Uri.parse('https://example.com/x')]);
  });

  // #4408: Ctrl+B and Ctrl+I (Cmd on Apple platforms) wrap the selection.
  for (final (platform, modifier) in const [
    (TargetPlatform.linux, LogicalKeyboardKey.controlLeft),
    (TargetPlatform.windows, LogicalKeyboardKey.controlLeft),
    (TargetPlatform.macOS, LogicalKeyboardKey.metaLeft),
  ]) {
    testWidgets('bold and italic shortcuts wrap the selection on '
        '${platform.name}', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final sent = <String>[];
      await pumpAt(tester, QuarkMessageComposer(onSend: sent.add));
      await tester.enterText(find.byKey(field), 'lunch at noon');
      final controller = tester
          .widget<TextField>(find.byKey(field))
          .controller!;

      Future<void> chord(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(modifier);
        await tester.pump();
      }

      controller.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 5,
      );
      await chord(LogicalKeyboardKey.keyB);
      expect(controller.text, '**lunch** at noon');
      expect(
        controller.selection,
        const TextSelection(baseOffset: 2, extentOffset: 7),
      );

      controller.selection = const TextSelection(
        baseOffset: 13,
        extentOffset: 17,
      );
      await chord(LogicalKeyboardKey.keyI);
      expect(controller.text, '**lunch** at *noon*');

      // Nothing selected: the caret lands between the markers.
      controller.selection = const TextSelection.collapsed(offset: 19);
      await chord(LogicalKeyboardKey.keyB);
      expect(controller.text, '**lunch** at *noon*****');
      expect(controller.selection, const TextSelection.collapsed(offset: 21));
      expect(sent, isEmpty);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  // #4409: emoji button, picker, :shortcode autocomplete, and instant conversion.
  // cspell:ignore tada thumbsup
  group('emoji (#4409)', () {
    const emojiButton = ValueKey('message_composer_emoji');
    const suggestions = ValueKey('emoji_suggestions');

    testBothViewports('lays out the emoji button beside attach', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: QuarkMessageComposer(
              onSend: (_) {},
              onAttach: () {},
              permissions: ChatPermissionPreset.member.permissions,
            ),
          ),
        ),
        size: size,
      );

      expect(find.byKey(emojiButton), findsOneWidget);
      expect(find.byTooltip('Emoji'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(emojiButton),
          matching: find.byIcon(QuarkIcons.add_reaction_outlined),
        ),
        findsOneWidget,
      );
      final emojiBox = tester.getRect(find.byKey(emojiButton));
      final attachBox = tester.getRect(find.byKey(attach));
      final fieldBox = tester.getRect(find.byKey(field));
      expect(emojiBox.left, greaterThanOrEqualTo(attachBox.right - 1));
      expect((emojiBox.bottom - fieldBox.bottom).abs(), lessThan(1));
      await expectTapTargetGuidelines(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'desktop picker inserts at cursor, stays open, and restores focus',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await pumpAt(
          tester,
          Align(
            alignment: Alignment.bottomCenter,
            child: QuarkMessageComposer(onSend: (_) {}),
          ),
        );
        final controller = tester
            .widget<TextField>(find.byKey(field))
            .controller!;
        final focus = tester.widget<TextField>(find.byKey(field)).focusNode!;

        await tester.enterText(find.byKey(field), 'hello world');
        controller.selection = const TextSelection.collapsed(offset: 5);
        await tester.pump();

        await tester.tap(find.byKey(emojiButton));
        await tester.pumpAndSettle();
        expect(find.byType(ChatEmojiPicker), findsOneWidget);
        expect(find.text('Emoji'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('message_react_composer_😀')),
        );
        await tester.pump();
        expect(controller.text, 'hello😀 world');
        expect(find.byType(ChatEmojiPicker), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('message_react_composer_😃')),
        );
        await tester.pump();
        expect(controller.text, 'hello😀😃 world');

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(ChatEmojiPicker), findsNothing);
        expect(focus.hasFocus, isTrue);

        // Clicking outside also dismisses and returns focus to the field.
        await tester.tap(find.byKey(emojiButton));
        await tester.pumpAndSettle();
        expect(find.byType(ChatEmojiPicker), findsOneWidget);
        await tester.tapAt(const Offset(8, 8));
        await tester.pumpAndSettle();
        expect(find.byType(ChatEmojiPicker), findsNothing);
        expect(focus.hasFocus, isTrue);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets('mobile picker inserts at cursor, closes, and restores focus', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(onSend: (_) {}),
        ),
      );
      final controller = tester
          .widget<TextField>(find.byKey(field))
          .controller!;
      final focus = tester.widget<TextField>(find.byKey(field)).focusNode!;

      await tester.enterText(find.byKey(field), 'hi ');
      await tester.tap(find.byKey(emojiButton));
      await tester.pumpAndSettle();
      expect(find.byType(ChatEmojiPicker), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('message_react_composer_😀')));
      await tester.pumpAndSettle();
      expect(find.byType(ChatEmojiPicker), findsNothing);
      expect(controller.text, 'hi 😀');
      expect(focus.hasFocus, isTrue);
      debugDefaultTargetPlatformOverride = null;
    });

    testBothViewports('typing : plus two chars suggests matching shortcodes', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(onSend: (_) {}),
        ),
        size: size,
      );
      final controller = tester
          .widget<TextField>(find.byKey(field))
          .controller!;

      await tester.enterText(find.byKey(field), 'hi :t');
      await tester.pump();
      expect(find.byKey(suggestions), findsNothing);

      await tester.enterText(find.byKey(field), 'hi :ta');
      await tester.pump();
      expect(find.byKey(suggestions), findsOneWidget);
      expect(
        find.byKey(const ValueKey('emoji_suggestion_tada')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('emoji_suggestion_tada')));
      await tester.pump();
      expect(controller.text, 'hi 🎉');
      expect(find.byKey(suggestions), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'keyboard navigates, picks, and escapes :shortcode suggestions',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final sent = <String>[];
        await pumpAt(
          tester,
          Align(
            alignment: Alignment.bottomCenter,
            child: QuarkMessageComposer(onSend: sent.add),
          ),
        );
        String highlighted() => tester
            .widget<QuarkEmojiSuggestions>(find.byType(QuarkEmojiSuggestions))
            .highlighted!;
        final controller = tester
            .widget<TextField>(find.byKey(field))
            .controller!;

        await tester.enterText(find.byKey(field), ':th');
        await tester.pump();
        final first = highlighted();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        final second = highlighted();
        expect(second, isNot(first));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(highlighted(), first);

        // Enter confirms the suggestion rather than sending.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(controller.text, ChatEmojis.lookup(first));
        expect(sent, isEmpty);

        // Tab inserts the highlighted suggestion too.
        await tester.enterText(find.byKey(field), 'yay :ta');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(controller.text, 'yay 🎉');

        // Escape dismisses until a new `:` word is started, so Enter sends.
        await tester.enterText(find.byKey(field), ':th');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byKey(suggestions), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(sent, [':th']);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'completing :name: converts outside code and leaves code alone',
      (tester) async {
        await pumpAt(tester, QuarkMessageComposer(onSend: (_) {}));
        final controller = tester
            .widget<TextField>(find.byKey(field))
            .controller!;

        await tester.enterText(find.byKey(field), 'hi :tada:');
        await tester.pump();
        expect(controller.text, 'hi 🎉');

        await tester.enterText(find.byKey(field), '👍 :thumbsup:');
        await tester.pump();
        expect(controller.text, '👍 👍');

        await tester.enterText(find.byKey(field), '`:tada:`');
        await tester.pump();
        expect(controller.text, '`:tada:`');

        await tester.enterText(find.byKey(field), '```\n:tada:\n```');
        await tester.pump();
        expect(controller.text, '```\n:tada:\n```');
      },
    );

    testWidgets(
      'restoring initialText and deleting back into a colon keep :name: literal',
      (tester) async {
        await pumpAt(
          tester,
          QuarkMessageComposer(initialText: ':tada:', onSend: (_) {}),
        );
        var controller = tester
            .widget<TextField>(find.byKey(field))
            .controller!;
        expect(controller.text, ':tada:');

        await pumpAt(
          tester,
          QuarkMessageComposer(
            key: const ValueKey('backspace'),
            initialText: ':tada:x',
            onSend: (_) {},
          ),
        );
        controller = tester.widget<TextField>(find.byKey(field)).controller!;
        await tester.showKeyboard(find.byKey(field));
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: ':tada:',
            selection: TextSelection.collapsed(offset: 6),
          ),
        );
        await tester.pump();
        expect(controller.text, ':tada:');
      },
    );
  });

  group('stickers (#4410)', () {
    const emojiButton = ValueKey('message_composer_emoji');
    const stickerTab = ValueKey('sticker_tab');

    testBothViewports('a tapped sticker is sent at once and the draft stays', (
      tester,
      size,
    ) async {
      final stickers = <ChatStickerItem>[];
      final sent = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(
            onSend: sent.add,
            onSendSticker: stickers.add,
          ),
        ),
        size: size,
      );
      await tester.enterText(find.byKey(field), 'half written');
      await tester.tap(find.byKey(emojiButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(stickerTab));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sticker_good-morning')));
      await tester.pumpAndSettle();

      expect(stickers, [ChatStickers.find('quark', 'good-morning')]);
      expect(sent, isEmpty);
      expect(find.byType(ChatEmojiPicker), findsNothing);
      expect(find.text('half written'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('without onSendSticker the picker has no Stickers tab', (
      tester,
    ) async {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(onSend: (_) {}),
        ),
      );
      await tester.tap(find.byKey(emojiButton));
      await tester.pumpAndSettle();

      expect(find.byType(ChatEmojiPicker), findsOneWidget);
      expect(find.byKey(stickerTab), findsNothing);
    });

    testWidgets('slow mode leaves the Stickers tab out', (tester) async {
      final clock = DateTime.utc(2026, 1, 1, 12);
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(
            onSend: (_) {},
            onSendSticker: (_) {},
            slowModeUntil: clock.add(const Duration(seconds: 30)),
            now: () => clock,
          ),
        ),
      );
      await tester.tap(find.byKey(emojiButton));
      await tester.pumpAndSettle();

      expect(find.byType(ChatEmojiPicker), findsOneWidget);
      expect(find.byKey(stickerTab), findsNothing);
    });
  });

  // #5198: a picked file waits above the field until send, and goes with
  // whatever is typed, or with nothing typed.
  group('staged attachment', () {
    const photo = ChatAttachmentItem(
      id: 'staged',
      name: 'cat.png',
      mime: 'image/png',
      size: 2048,
      kind: ChatAttachmentKind.image,
    );
    const remove = ValueKey('message_composer_remove_attachment');

    testBothViewports('shows it, sends with empty text, and removes', (
      tester,
      size,
    ) async {
      final sent = <String>[];
      var removed = 0;
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(
            onSend: sent.add,
            attachment: photo,
            attachmentThumbnailBuilder: (context, item) =>
                const ColoredBox(color: Color(0xFF00FF00)),
            onRemoveAttachment: () => removed++,
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('chat_attachment_staged')), findsOne);
      expect(find.text('cat.png'), findsOneWidget);
      expect(tester.widget<IconButton>(find.byKey(send)).onPressed, isNotNull);

      await tester.tap(find.byKey(remove));
      expect(removed, 1);

      await tester.tap(find.byKey(send));
      await tester.pump();
      expect(sent, ['']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('while it sends, shows a loader and refuses send and remove', (
      tester,
    ) async {
      final sent = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(
            onSend: sent.add,
            attachment: photo,
            isSendingAttachment: true,
            onRemoveAttachment: () {},
          ),
        ),
      );

      expect(find.byKey(remove), findsNothing);
      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(tester.widget<IconButton>(find.byKey(send)).onPressed, isNull);
      await tester.enterText(find.byKey(field), 'next');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(sent, isEmpty);
    });

    testWidgets('sends the typed text as its caption', (tester) async {
      final sent = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkMessageComposer(onSend: sent.add, attachment: photo),
        ),
      );

      await tester.enterText(find.byKey(field), ' look ');
      await tester.pump();
      await tester.tap(find.byKey(send));
      await tester.pump();

      expect(sent, ['look']);
    });
  });

  group('household emoji (#5366)', () {
    const button = ValueKey('message_composer_emoji');
    const ourDog = ValueKey('message_react_composer_:our-dog:');

    Widget composer({
      Map<String, ImageProvider>? emoji,
      ValueChanged<String>? onSend,
      VoidCallback? onAdd,
      ValueChanged<String>? onRemove,
    }) => Align(
      alignment: Alignment.bottomCenter,
      child: QuarkMessageComposer(
        onSend: onSend ?? (_) {},
        householdEmoji: emoji ?? household,
        onAddEmoji: onAdd,
        onRemoveEmoji: onRemove,
      ),
    );

    TextEditingValue value(WidgetTester tester) =>
        tester.widget<TextField>(find.byKey(field)).controller!.value;

    testWidgets('one picked goes in at the cursor as its text', (tester) async {
      final sent = <String>[];
      await pumpAt(tester, composer(onSend: sent.add));
      await tester.enterText(find.byKey(field), 'hi  there');
      tester.widget<TextField>(find.byKey(field)).controller!.selection =
          const TextSelection.collapsed(offset: 3);
      await tester.tap(find.byKey(button));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ourDog));
      await tester.pumpAndSettle();

      expect(value(tester).text, 'hi :our-dog: there');
      expect(value(tester).selection.baseOffset, 12);
      await tester.tap(find.byKey(send));
      expect(sent, ['hi :our-dog: there']);
    });

    testBothViewports('typing :our offers it with its picture', (
      tester,
      size,
    ) async {
      await pumpAt(tester, composer(), size: size);
      await tester.enterText(find.byKey(field), 'hi :our');
      await tester.pump();
      const row = ValueKey('emoji_suggestion_our-dog');
      expect(
        find.descendant(
          of: find.byKey(row),
          matching: find.byType(ChatHouseholdEmojiImage),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(row));
      await tester.pump();
      expect(value(tester).text, 'hi :our-dog:');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the open picker follows what is added and removed', (
      tester,
    ) async {
      var adds = 0;
      final removed = <String>[];
      Widget build(Map<String, ImageProvider> emoji) =>
          composer(emoji: emoji, onAdd: () => adds++, onRemove: removed.add);
      await pumpAt(tester, build(const {}));
      await tester.tap(find.byKey(button));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('household_emoji_add')));
      expect(adds, 1);
      expect(find.byKey(ourDog), findsNothing);

      await pumpAt(tester, build(household));
      await tester.pump();
      expect(find.byKey(ourDog), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('household_emoji_remove')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('household_emoji_remove_our-dog')),
      );
      expect(removed, ['our-dog']);

      await pumpAt(tester, build(const {}));
      await tester.pump();
      expect(find.byType(ChatHouseholdEmojiImage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  // #5386: people read and type nicknames; what leaves is the username.
  group('nicknames', () {
    const labels = {'ann': 'Annie Lee'};

    Future<void> pumpNamed(
      WidgetTester tester, {
      required ValueChanged<String> onSend,
      ValueChanged<String>? onChanged,
      String initialText = '',
      Map<String, String> labels = labels,
      int? maxLength,
    }) => pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkMessageComposer(
          onSend: onSend,
          onChanged: onChanged,
          initialText: initialText,
          mentionNames: const ['ann', 'bob'],
          mentionLabels: labels,
          maxLength: maxLength,
        ),
      ),
    );

    String text(WidgetTester tester) =>
        tester.widget<TextField>(find.byKey(field)).controller!.text;

    for (final typed in ['hi @ann', 'hi @Annie']) {
      testWidgets('$typed picks the nickname and sends the username', (
        tester,
      ) async {
        final sent = <String>[];
        final drafts = <String>[];
        await pumpNamed(tester, onSend: sent.add, onChanged: drafts.add);

        await tester.enterText(find.byKey(field), typed);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('mention_suggestion_ann')));
        await tester.pump();
        expect(text(tester), 'hi @Annie Lee ');
        expect(drafts.last, 'hi @ann ');

        await tester.tap(find.byKey(send));
        await tester.pump();
        expect(sent, ['hi @ann']);
      });
    }

    testWidgets('text already written shows the nickname', (tester) async {
      final sent = <String>[];
      await pumpNamed(tester, onSend: sent.add, initialText: 'ask @ann');
      expect(text(tester), 'ask @Annie Lee');

      await tester.tap(find.byKey(send));
      expect(sent, ['ask @ann']);
    });

    testWidgets('a nickname changed meanwhile keeps the mention', (
      tester,
    ) async {
      final sent = <String>[];
      await pumpNamed(tester, onSend: sent.add, initialText: 'ask @ann now');
      await pumpNamed(tester, onSend: sent.add, labels: const {'ann': 'Nan'});
      await tester.pump();
      expect(text(tester), 'ask @Nan now');

      await pumpNamed(tester, onSend: sent.add, labels: const {});
      await tester.pump();
      expect(text(tester), 'ask @ann now');
      await tester.tap(find.byKey(send));
      expect(sent, ['ask @ann now']);
    });

    testWidgets('the limit counts what is sent', (tester) async {
      final sent = <String>[];
      await pumpNamed(
        tester,
        onSend: sent.add,
        initialText: 'ask @ann',
        maxLength: 8,
      );
      await tester.tap(find.byKey(send));
      expect(sent, ['ask @ann']);
    });
  });

  group('deliver later (#5499)', () {
    const scheduleButton = ValueKey('message_composer_deliver_later');

    testBothViewports(
      'enables Deliver later with draft, keeps text on cancel, and clears on schedule',
      (tester, size) async {
        final scheduled = <String>[];
        var shouldConfirm = false;
        await pumpAt(
          tester,
          Align(
            alignment: Alignment.bottomCenter,
            child: QuarkMessageComposer(
              onSend: (_) {},
              onScheduleSend: (text) {
                scheduled.add(text);
                return shouldConfirm;
              },
            ),
          ),
          size: size,
        );

        // Disabled while blank.
        final emptyBtn = tester.widget<IconButton>(
          find.descendant(
            of: find.byKey(scheduleButton),
            matching: find.byType(IconButton),
          ),
        );
        expect(emptyBtn.onPressed, isNull);

        await tester.enterText(find.byKey(field), '  Good morning!  ');
        await tester.pump();

        // Dismissed sheet (returns false) keeps text in the field.
        await tester.tap(find.byKey(scheduleButton));
        await tester.pump();
        expect(scheduled, ['Good morning!']);
        expect(
          tester.widget<TextField>(find.byKey(field)).controller!.text,
          '  Good morning!  ',
        );

        // Confirmed schedule (returns true) clears the field.
        shouldConfirm = true;
        await tester.tap(find.byKey(scheduleButton));
        await tester.pump();
        expect(scheduled, ['Good morning!', 'Good morning!']);
        expect(
          tester.widget<TextField>(find.byKey(field)).controller!.text,
          isEmpty,
        );
        expect(tester.takeException(), isNull);
        await expectTapTargetGuidelines(tester);
      },
    );
  });
}
