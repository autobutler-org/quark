// cspell:ignore tada
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The full reaction picker (#3452): every emoji, searched by name, and a
/// dismissal that chooses nothing.
void main() {
  const search = ValueKey('message_emoji_search_m1');
  const close = ValueKey('message_emoji_close_m1');

  testBothViewports('lays out the search and the first emoji', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ChatEmojiPicker(messageId: 'm1', onPick: (_) {}, onClose: () {}),
      size: size,
    );

    expect(find.byKey(search), findsOneWidget);
    expect(find.text('Add reaction'), findsOneWidget);
    expect(find.byKey(const ValueKey('message_react_m1_😀')), findsOneWidget);
    expect(find.text('Smileys & Emotion'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('search filters by name and shortcode and custom title', (
    tester,
    size,
  ) async {
    String? picked;
    await pumpAt(
      tester,
      ChatEmojiPicker(
        messageId: 'm1',
        title: 'Emoji',
        onPick: (emoji) => picked = emoji,
        onClose: () {},
      ),
      size: size,
    );

    expect(find.text('Emoji'), findsOneWidget);
    await tester.enterText(find.byKey(search), 'tada');
    await tester.pump();

    expect(find.byKey(const ValueKey('message_react_m1_🎉')), findsOneWidget);
    await tester.enterText(find.byKey(search), 'party popper');
    await tester.pump();

    expect(find.byKey(const ValueKey('message_react_m1_🎉')), findsOneWidget);
    expect(find.byKey(const ValueKey('message_react_m1_😀')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('message_react_m1_🎉')));
    expect(picked, '🎉');
    expect(tester.takeException(), isNull);
  });

  bool searchFocused(WidgetTester tester) => tester
      .widget<EditableText>(
        find.descendant(
          of: find.byKey(search),
          matching: find.byType(EditableText),
        ),
      )
      .focusNode
      .hasFocus;

  testWidgets('the search waits for a tap on a touch screen (#4073)', (
    tester,
  ) async {
    await pumpAt(
      tester,
      ChatEmojiPicker(messageId: 'm1', onPick: (_) {}, onClose: () {}),
    );

    // Focused, it would raise the keyboard over the grid.
    expect(searchFocused(tester), isFalse);
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('the search takes focus with a keyboard and pointer', (
    tester,
  ) async {
    await pumpAt(
      tester,
      ChatEmojiPicker(messageId: 'm1', onPick: (_) {}, onClose: () {}),
    );

    expect(searchFocused(tester), isTrue);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('a search with no name match says so', (tester) async {
    await pumpAt(
      tester,
      ChatEmojiPicker(messageId: 'm1', onPick: (_) {}, onClose: () {}),
    );

    await tester.enterText(find.byKey(search), 'no such emoji');
    await tester.pump();

    expect(find.text('No matches'), findsOneWidget);
    expect(find.byKey(const ValueKey('message_react_m1_😀')), findsNothing);
  });

  testWidgets('closing and dismissing the dialog choose nothing', (
    tester,
  ) async {
    String? result = 'unset';
    await pumpAt(
      tester,
      Builder(
        builder: (context) => FilledButton(
          onPressed: () {
            showChatEmojiPicker(context, messageId: 'm1').then((emoji) {
              result = emoji;
            });
          },
          child: const Text('open'),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatEmojiPicker), findsOneWidget);

    await tester.tap(find.byKey(close));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.byType(ChatEmojiPicker), findsNothing);

    result = 'unset';
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.byType(ChatEmojiPicker), findsNothing);
  });

  group('stickers (#4410)', () {
    const stickerTab = ValueKey('sticker_tab');
    const emojiTab = ValueKey('emoji_tab');
    const stickerSearch = ValueKey('sticker_search');
    const wavingCat = ValueKey('sticker_waving-cat');

    testWidgets('a picker with no sticker callback has no tabs', (
      tester,
    ) async {
      await pumpAt(
        tester,
        ChatEmojiPicker(messageId: 'm1', onPick: (_) {}, onClose: () {}),
      );

      expect(find.byKey(stickerTab), findsNothing);
      expect(find.byKey(emojiTab), findsNothing);
    });

    testBothViewports('opens on Emoji and lists the stickers by group', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        ChatEmojiPicker(
          messageId: 'composer',
          title: 'Emoji',
          onPick: (_) {},
          onPickSticker: (_) {},
          onClose: () {},
        ),
        size: size,
      );

      expect(find.byKey(emojiTab), findsOneWidget);
      expect(
        find.byKey(const ValueKey('message_emoji_search_composer')),
        findsOneWidget,
      );
      expect(find.byKey(wavingCat), findsNothing);

      await tester.tap(find.byKey(stickerTab));
      await tester.pump();

      expect(find.byKey(stickerSearch), findsOneWidget);
      expect(find.text('Search stickers'), findsOneWidget);
      expect(find.text('Greetings'), findsOneWidget);
      expect(find.byKey(wavingCat), findsOneWidget);
      expect(
        tester.getSize(find.byKey(wavingCat)).width,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('search matches a sticker by name and by tag', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        ChatEmojiPicker(
          messageId: 'composer',
          onPick: (_) {},
          onPickSticker: (_) {},
          onClose: () {},
        ),
        size: size,
      );
      await tester.tap(find.byKey(stickerTab));
      await tester.pump();

      await tester.enterText(find.byKey(stickerSearch), 'Birthday');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('sticker_birthday-cake')),
        findsOneWidget,
      );
      // A tag: the gift is for birthdays too.
      expect(find.byKey(const ValueKey('sticker_gift')), findsOneWidget);
      expect(find.byKey(wavingCat), findsNothing);

      await tester.enterText(find.byKey(stickerSearch), 'zebra');
      await tester.pump();
      expect(find.text('No stickers match'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap on a sticker hands it over', (tester) async {
      ChatStickerItem? picked;
      String? emoji;
      await pumpAt(
        tester,
        ChatEmojiPicker(
          messageId: 'composer',
          onPick: (e) => emoji = e,
          onPickSticker: (sticker) => picked = sticker,
          onClose: () {},
        ),
      );
      await tester.tap(find.byKey(stickerTab));
      await tester.pump();
      await tester.tap(find.byKey(wavingCat));

      expect(picked, ChatStickers.find('quark', 'waving-cat'));
      expect(emoji, isNull);
    });

    testWidgets('each tab keeps its own search', (tester) async {
      await pumpAt(
        tester,
        ChatEmojiPicker(
          messageId: 'composer',
          onPick: (_) {},
          onPickSticker: (_) {},
          onClose: () {},
        ),
      );
      const emojiSearch = ValueKey('message_emoji_search_composer');
      await tester.enterText(find.byKey(emojiSearch), 'tada');
      await tester.tap(find.byKey(stickerTab));
      await tester.pump();
      await tester.enterText(find.byKey(stickerSearch), 'cat');
      await tester.tap(find.byKey(emojiTab));
      await tester.pump();

      expect(find.text('tada'), findsOneWidget);
      await tester.tap(find.byKey(stickerTab));
      await tester.pump();
      expect(find.text('cat'), findsOneWidget);
    });
  });
}
