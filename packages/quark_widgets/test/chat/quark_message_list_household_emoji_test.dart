import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// Household emoji (#5366) in a channel's messages: selected and copied as
/// text on a computer, and never offered as a reaction.
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));

  ChatMessageItem msg(String id, String body, {bool isUnverified = false}) =>
      ChatMessageItem(
        id: id,
        authorId: 'ada',
        authorName: 'Ada',
        sentAt: DateTime(2026, 9, 23, 9),
        body: body,
        isUnverified: isUnverified,
      );

  Widget list(List<ChatMessageItem> messages) => QuarkMessageList(
    messages: messages,
    householdEmoji: household,
    onReact: (_, _) {},
  );

  testBothViewports('a message draws the picture', (tester, size) async {
    await pumpAt(tester, list([msg('m1', 'hi :our-dog:')]), size: size);
    expect(find.byType(ChatHouseholdEmojiImage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the reaction picker leaves them out', (tester) async {
    await pumpAt(tester, list([msg('m1', 'hello')]));
    await tester.tap(key('message_react_m1'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_react_m1_more'));
    await tester.pumpAndSettle();

    expect(find.byType(ChatEmojiPicker), findsOneWidget);
    expect(find.text('Custom'), findsNothing);
    expect(key('message_react_m1_:our-dog:'), findsNothing);
  });

  group('selecting with a mouse', () {
    /// What the copy shortcut puts on the clipboard after dragging from
    /// [from] to [to].
    Future<String?> copyDrag(
      WidgetTester tester,
      Offset from,
      Offset to,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(Offset.lerp(from, to, 0.5)!);
      await tester.pump();
      await gesture.moveTo(to);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.meta
          : LogicalKeyboardKey.control;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(modifier);
      await tester.pump();
      return copied;
    }

    const desktop = TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    });

    testWidgets('copies the text that stands for the picture, both ways', (
      tester,
    ) async {
      const text = 'see :our-dog::our-dog: and :grandma_ann: now';
      await pumpAt(tester, list([msg('m1', text)]));
      final body = tester.getRect(key('message_body_m1'));
      final start = body.centerLeft + const Offset(1, 0);
      final end = body.centerRight + const Offset(20, 0);

      expect(await copyDrag(tester, start, end), text);
      expect(await copyDrag(tester, end, start), text);
    }, variant: desktop);

    testWidgets('a picture is copied whole or not at all', (tester) async {
      await pumpAt(tester, list([msg('m1', 'see :our-dog: now')]));
      final start =
          tester.getRect(key('message_body_m1')).centerLeft +
          const Offset(1, 0);
      final picture = tester.getRect(find.byType(ChatHouseholdEmojiImage));

      expect(await copyDrag(tester, start, picture.center), 'see :our-dog:');
      expect(
        await copyDrag(tester, start, picture.centerLeft - const Offset(5, 0)),
        isNot(contains('dog')),
      );
    }, variant: desktop);

    testWidgets('copies from a big one, and across messages', (tester) async {
      await pumpAt(
        tester,
        // Newest first.
        list([msg('m2', 'then :our-dog: ran'), msg('m1', ':our-dog: 🎉')]),
      );
      final first = tester.getRect(key('message_body_m1'));
      final last = tester.getRect(key('message_body_m2'));
      final copied = await copyDrag(
        tester,
        first.centerLeft + const Offset(1, 0),
        last.centerRight + const Offset(20, 0),
      );
      expect(copied, contains(':our-dog: 🎉'));
      expect(copied, contains('then :our-dog: ran'));
    }, variant: desktop);

    testWidgets('a click elsewhere clears it', (tester) async {
      await pumpAt(tester, list([msg('m1', ':our-dog: hi')]));
      final body = tester.getRect(key('message_body_m1'));
      await copyDrag(
        tester,
        body.centerLeft + const Offset(1, 0),
        body.centerRight,
      );
      final empty = body.centerRight + const Offset(200, 0);
      expect(await copyDrag(tester, empty, empty), isEmpty);
    }, variant: desktop);
  });
}
