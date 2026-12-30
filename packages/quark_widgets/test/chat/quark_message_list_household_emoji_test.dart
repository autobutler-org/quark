import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// Household emoji (#5366) in a channel's messages, selected and copied as
/// text on a computer, and as reactions.
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));

  ChatMessageItem msg(
    String id,
    String body, {
    bool isUnverified = false,
    List<ChatReactionItem> reactions = const [],
  }) => ChatMessageItem(
    id: id,
    authorId: 'ada',
    authorName: 'Ada',
    sentAt: DateTime(2026, 9, 23, 9),
    body: body,
    isUnverified: isUnverified,
    reactions: reactions,
  );

  Widget list(
    List<ChatMessageItem> messages, {
    void Function(String id, String emoji)? onReact,
  }) => QuarkMessageList(
    messages: messages,
    householdEmoji: household,
    onReact: onReact ?? (_, _) {},
  );

  testBothViewports('a message draws the picture', (tester, size) async {
    await pumpAt(tester, list([msg('m1', 'hi :our-dog:')]), size: size);
    expect(find.byType(ChatHouseholdEmojiImage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('as a reaction', () {
    const dog = 'message_reaction_m1_:our-dog:';
    const longName = 'a-name-of-exactly-32-characters_';
    Finder pictureIn(String chip) => find.descendant(
      of: key(chip),
      matching: find.byType(ChatHouseholdEmojiImage),
    );

    testBothViewports('draws the picture, and is read by its name', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        list([
          msg(
            'm1',
            'hi',
            reactions: const [
              ChatReactionItem(emoji: ':our-dog:', count: 2, reactedByMe: true),
              ChatReactionItem(emoji: '👍', count: 1),
            ],
          ),
        ]),
        size: size,
      );

      expect(pictureIn(dog), findsOneWidget);
      expect(pictureIn('message_reaction_m1_👍'), findsNothing);
      expect(tester.getSemantics(key(dog)).label, 'our-dog 2, including you');
      // Level with the others, whatever the picture's own size.
      expect(
        tester.getCenter(key(dog)).dy,
        tester.getCenter(key('message_reaction_m1_👍')).dy,
      );
      expect(tester.takeException(), isNull);
    });

    // Nobody has added it, it was removed, or its picture hasn't arrived.
    // `:tada:` is a built-in shortcode, which a household one never replaces.
    testBothViewports(
      'one with no picture here is its name, even the longest',
      (tester, size) async {
        expect(longName, hasLength(ChatEmojis.maxHouseholdNameLength));
        const names = [':$longName:', ':tada:', ':our-dog: x', 'our-dog'];
        await pumpAt(
          tester,
          QuarkMessageList(
            messages: [
              msg(
                'm1',
                'hi',
                reactions: [
                  for (final name in names)
                    ChatReactionItem(emoji: name, count: 100),
                ],
              ),
            ],
            householdEmoji: {...household, 'tada': householdPicture},
            onReact: (_, _) {},
          ),
          size: size,
        );

        expect(find.byType(ChatHouseholdEmojiImage), findsNothing);
        for (final name in names) {
          expect(find.text('$name 100'), findsOneWidget);
          final chip = tester.getRect(key('message_reaction_m1_$name'));
          expect(chip.right, lessThanOrEqualTo(size.width));
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('only the reaction itself answers a click', (tester) async {
      final reacted = <String>[];
      await pumpAt(
        tester,
        list([
          msg(
            'm1',
            'hi',
            reactions: const [ChatReactionItem(emoji: ':our-dog:', count: 1)],
          ),
        ], onReact: (id, emoji) => reacted.add('$id $emoji')),
      );
      final chip = tester.getRect(key(dog));
      await tester.tapAt(chip.topCenter - const Offset(0, 4));
      await tester.tapAt(chip.bottomCenter + const Offset(0, 4));
      await tester.pump();
      expect(reacted, isEmpty);

      await tester.tapAt(tester.getCenter(pictureIn(dog)));
      await tester.pump();
      expect(reacted, ['m1 :our-dog:']);
    }, variant: TargetPlatformVariant.desktop());

    /// Picks `our-dog` in the picker "More emoji" just opened.
    Future<void> pickDog(WidgetTester tester, List<String> reacted) async {
      await tester.pumpAndSettle();
      expect(find.text('Custom'), findsOneWidget);
      // Adding and removing stay in the composer's picker.
      expect(key('household_emoji_add'), findsNothing);
      expect(key('household_emoji_remove'), findsNothing);
      await tester.tap(key('message_react_m1_:our-dog:'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatEmojiPicker), findsNothing);
      expect(reacted, ['m1 :our-dog:']);
    }

    testBothViewports('is offered by the add-reaction button', (
      tester,
      size,
    ) async {
      final reacted = <String>[];
      await pumpAt(
        tester,
        list([
          msg('m1', 'hello'),
        ], onReact: (id, emoji) => reacted.add('$id $emoji')),
        size: size,
      );
      await tester.tap(key('message_react_m1'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_react_m1_more'));
      await pickDog(tester, reacted);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('is offered by the message menu', (tester) async {
      final reacted = <String>[];
      await pumpAt(
        tester,
        list([
          msg('m1', 'hello'),
        ], onReact: (id, emoji) => reacted.add('$id $emoji')),
      );
      await tester.tap(key('message_menu_m1'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_menu_react_m1'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_menu_react_m1_more'));
      await pickDog(tester, reacted);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('is offered by a long press', (tester) async {
      final reacted = <String>[];
      await pumpAt(
        tester,
        list([
          msg('m1', 'hello'),
        ], onReact: (id, emoji) => reacted.add('$id $emoji')),
        size: narrowViewport,
      );
      await tester.longPress(key('message_body_m1'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_menu_react_m1_more'));
      await pickDog(tester, reacted);
    }, variant: TargetPlatformVariant.mobile());

    testWidgets('a household with none has no group', (tester) async {
      await pumpAt(
        tester,
        QuarkMessageList(messages: [msg('m1', 'hello')], onReact: (_, _) {}),
      );
      await tester.tap(key('message_react_m1'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_react_m1_more'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatEmojiPicker), findsOneWidget);
      expect(find.text('Custom'), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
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
