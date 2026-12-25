import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/chat/quark_message_list/chat_message_row/chat_message_body.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// The [TextSpan]s whose own text is [text], across every paragraph drawn.
List<TextSpan> _spans(WidgetTester tester, String text) {
  final found = <TextSpan>[];
  for (final widget in tester.widgetList<RichText>(find.byType(RichText))) {
    widget.text.visitChildren((span) {
      if (span is TextSpan && span.text == text) found.add(span);
      return true;
    });
  }
  return found;
}

/// Everything drawn as text, paragraphs one after another.
String _drawn(WidgetTester tester) => tester
    .widgetList<RichText>(find.byType(RichText))
    .map((widget) => widget.text.toPlainText())
    .join('\n');

/// A message body as `ChatMessageRow` draws it, in a column as wide as the
/// row gives it.
Widget _body(
  String text, {
  ValueChanged<Uri>? onOpenLink,
  Future<void> Function(String)? onCopyCode,
  List<String> mentionNames = const [],
  String? selfName,
  Map<String, ImageProvider> householdEmoji = const {},
}) => Padding(
  padding: const EdgeInsets.all(16),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ChatMessageBody(
        text: text,
        onOpenLink: onOpenLink,
        onCopyCode: onCopyCode,
        mentionNames: mentionNames,
        selfName: selfName,
        householdEmoji: householdEmoji,
      ),
    ],
  ),
);

/// A chat message's Markdown, drawn (#4408).
void main() {
  testBothViewports('draws bold, italic, strikethrough and inline code', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      _body('**bold** *italic* ~~gone~~ `code`'),
      size: size,
    );

    expect(find.text('bold italic gone code'), findsOneWidget);
    expect(_spans(tester, 'bold').single.style?.fontWeight, FontWeight.bold);
    expect(_spans(tester, 'italic').single.style?.fontStyle, FontStyle.italic);
    expect(
      _spans(tester, 'gone').single.style?.decoration,
      TextDecoration.lineThrough,
    );
    expect(_spans(tester, 'code').single.style?.fontFamily, 'monospace');
    expect(tester.takeException(), isNull);
  });

  testBothViewports('draws quotes and lists', (tester, size) async {
    await pumpAt(
      tester,
      _body('> quoted\n\n- apples\n- pears\n\n1. first\n2. second'),
      size: size,
    );

    for (final text in ['quoted', 'apples', 'pears', 'first', 'second']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.text('•'), findsNWidgets(2));
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a long code line scrolls inside its block', (
    tester,
    size,
  ) async {
    final long = 'x' * 400;
    await pumpAt(tester, _body('```\n$long\n  indented\n```'), size: size);

    expect(tester.takeException(), isNull);
    final scroll = find.byWidgetPredicate(
      (widget) =>
          widget is SingleChildScrollView &&
          widget.scrollDirection == Axis.horizontal,
    );
    expect(scroll, findsOneWidget);
    // The block is no wider than the screen, whatever its line.
    expect(tester.getSize(scroll).width, lessThanOrEqualTo(size.width));
    expect(_drawn(tester), contains('$long\n  indented'));
  });

  testBothViewports('headings, tables, HTML and images stay as typed', (
    tester,
    size,
  ) async {
    const image = '![tracker](https://evil.example.com/pixel.png)';
    await pumpAt(
      tester,
      _body('# Not a heading\n| a | b |\n<b>raw</b>\n$image'),
      size: size,
    );

    expect(
      find.text('# Not a heading\n| a | b |\n<b>raw</b>\n$image'),
      findsOneWidget,
    );
    expect(find.byType(Image), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a written link opens through onOpenLink', (tester) async {
    final opened = <Uri>[];
    await pumpAt(
      tester,
      _body(
        'read [the docs](https://example.com/docs)',
        onOpenLink: opened.add,
      ),
    );

    expect(find.text('read the docs'), findsOneWidget);
    final span = _spans(tester, 'the docs').single;
    expect(span.recognizer, isNotNull);
    await tester.tapOnText(find.textRange.ofSubstring('the docs'));
    expect(opened, [Uri.parse('https://example.com/docs')]);
  });

  testWidgets('a link to anything but the web is not a link', (tester) async {
    final opened = <Uri>[];
    await pumpAt(
      tester,
      _body('[click](javascript:alert(1))', onOpenLink: opened.add),
    );

    expect(find.text('[click](javascript:alert(1))'), findsOneWidget);
    for (final widget in tester.widgetList<RichText>(find.byType(RichText))) {
      widget.text.visitChildren((span) {
        expect((span as TextSpan).recognizer, isNull);
        return true;
      });
    }
  });

  testWidgets('without onOpenLink a written link is its label', (tester) async {
    await pumpAt(tester, _body('[docs](https://example.com)'));

    expect(find.text('docs'), findsOneWidget);
  });

  testWidgets('mentions and addresses highlight in formatted text, not code', (
    tester,
  ) async {
    await pumpAt(
      tester,
      _body(
        '**hi @ann, see https://a.example.com** `@ann https://b.example.com`',
        onOpenLink: (_) {},
        mentionNames: const ['ann'],
      ),
    );
    final tokens = QuarkTokens.of(tester.element(find.byType(ChatMessageBody)));

    final mention = _spans(tester, '@ann').single;
    expect(mention.style?.color, tokens.primary);
    expect(
      mention.style?.backgroundColor,
      ChatMentions.styleOf(tokens).backgroundColor,
    );
    expect(mention.style?.fontWeight, FontWeight.bold);
    final link = _spans(tester, 'https://a.example.com').single;
    expect(link.recognizer, isNotNull);
    expect(link.style?.fontWeight, FontWeight.bold);

    final code = _spans(tester, '@ann https://b.example.com').single;
    expect(code.recognizer, isNull);
    expect(code.style?.backgroundColor, tokens.card);
  });

  testWidgets('a code block copies its code and only its code', (tester) async {
    final copied = <String>[];
    await pumpAt(
      tester,
      _body(
        'Paste this:\n\n```\nssid: home\npass: hunter2\n```',
        onCopyCode: (code) async => copied.add(code),
      ),
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('chat_code_copy_0')),
        matching: find.byType(IconButton),
      ),
    );
    expect(copied, ['ssid: home\npass: hunter2']);
  });

  testWidgets('without onCopyCode a code block has no copy button', (
    tester,
  ) async {
    await pumpAt(tester, _body('```\ncode\n```'));

    expect(find.byKey(const ValueKey('chat_code_copy_0')), findsNothing);
    expect(find.text('code'), findsOneWidget);
  });

  group('big emoji (#4409)', () {
    double fontSizeOf(WidgetTester tester) =>
        tester.widget<RichText>(find.byType(RichText)).text.style!.fontSize!;

    for (final text in [
      '🎉',
      '🎉 👍',
      '  🎉\n👍 ❤️  ',
      '👍🏽',
      '👩‍👩‍👧',
      '👩‍👩‍👧 👩‍👩‍👧 👩‍👩‍👧',
    ]) {
      testBothViewports('renders ${text.trim()} large', (tester, size) async {
        await pumpAt(tester, _body('hi'), size: size);
        final normalSize = fontSizeOf(tester);

        await pumpAt(tester, _body(text), size: size);
        expect(fontSizeOf(tester), normalSize * ChatEmojis.bigEmojiScale);
        expect(tester.takeException(), isNull);
      });
    }

    for (final text in ['🎉👍❤️🔥', '👍🏽👍🏽👍🏽👍🏽', 'hi 🎉', '123']) {
      testBothViewports('renders $text at normal size', (tester, size) async {
        await pumpAt(tester, _body('hi'), size: size);
        final normalSize = fontSizeOf(tester);

        await pumpAt(tester, _body(text), size: size);
        expect(fontSizeOf(tester), normalSize);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('household emoji (#5366)', () {
    Finder pictures() => find.byType(ChatHouseholdEmojiImage);

    testBothViewports('draws in the line, at the height of the text', (
      tester,
      size,
    ) async {
      await pumpAt(tester, _body('plain words'), size: size);
      final plain = tester.getSize(find.byType(ChatMessageBody)).height;

      await pumpAt(
        tester,
        _body('hi :our-dog::our-dog: ok', householdEmoji: household),
        size: size,
      );

      expect(pictures(), findsNWidgets(2));
      final first = tester.getRect(pictures().first);
      final second = tester.getRect(pictures().last);
      expect(second.left, closeTo(first.right, 1));
      expect(
        tester.getSize(find.byType(ChatMessageBody)).height,
        lessThanOrEqualTo(plain * 1.35),
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('draws beside Markdown, a mention and a link', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        _body(
          '**good :our-dog:** @ada www.example.com :grandma_ann:\n'
          '- :our-dog: walks\n\n> :our-dog:',
          onOpenLink: (_) {},
          mentionNames: const ['ada'],
          householdEmoji: household,
        ),
        size: size,
      );

      expect(pictures(), findsNWidgets(4));
      expect(_spans(tester, '@ada'), hasLength(1));
      expect(_spans(tester, 'www.example.com'), hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('stays text in code, in a link and for an unknown name', (
      tester,
    ) async {
      for (final text in [
        '`:our-dog:` said',
        '```\n:our-dog:\n```',
        '[see :our-dog:](https://example.com)',
        'https://example.com/:our-dog:/x',
        'my :our-cat:',
      ]) {
        await pumpAt(
          tester,
          _body(text, onOpenLink: (_) {}, householdEmoji: household),
        );
        expect(pictures(), findsNothing, reason: text);
        expect(_drawn(tester), contains(':our-'), reason: text);
      }
    });

    testWidgets('underscores at the ends of a name are not emphasis', (
      tester,
    ) async {
      await pumpAt(
        tester,
        _body(
          'x :_dog_: and :our-dog:',
          householdEmoji: {...household, '_dog_': householdPicture},
        ),
      );
      expect(pictures(), findsNWidgets(2));
    });

    testWidgets('one to three alone draw large, Unicode ones counted', (
      tester,
    ) async {
      double width() => tester.getSize(pictures().first).width;
      await pumpAt(tester, _body('hi :our-dog:', householdEmoji: household));
      final inline = width();

      for (final text in [':our-dog:', ' :our-dog: 🎉 :our-dog:']) {
        await pumpAt(tester, _body(text, householdEmoji: household));
        expect(
          width(),
          closeTo(inline * ChatEmojis.bigEmojiScale, 0.01),
          reason: text,
        );
      }
      await pumpAt(
        tester,
        _body(':our-dog: 🎉 :our-dog: 🎉', householdEmoji: household),
      );
      expect(width(), inline);
    });

    testWidgets('a name drawn as text becomes the picture once it arrives, '
        'and text again once removed', (tester) async {
      await pumpAt(tester, _body('hi :our-dog:'));
      expect(pictures(), findsNothing);
      expect(find.text('hi :our-dog:'), findsOneWidget);

      await pumpAt(tester, _body('hi :our-dog:', householdEmoji: household));
      expect(pictures(), findsOneWidget);

      await pumpAt(tester, _body('hi :our-dog:'));
      expect(pictures(), findsNothing);
      expect(find.text('hi :our-dog:'), findsOneWidget);
    });

    testWidgets('a screen reader reads the name', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, _body('hi :our-dog:', householdEmoji: household));
      final node = tester.getSemantics(find.byType(ChatMessageBody));
      expect(node.label, 'hi \nour-dog');
      expect(node.flagsCollection.isImage, isFalse);
      handle.dispose();
    });

    testLargeText('grows with the text', (tester, size) async {
      await pumpAt(
        tester,
        _body('hi :our-dog:', householdEmoji: household),
        size: size,
      );
      // 14 px text, doubled.
      expect(tester.getRect(pictures()).width, greaterThan(30));
      expect(tester.takeException(), isNull);
    });
  });

  // #5386: matched by username, drawn as the nickname, and never in code.
  testWidgets('a mention shows the nickname', (tester) async {
    await pumpAt(
      tester,
      const ChatMessageBody(
        text: 'ask @ANN, not `@ann` or @bob',
        mentionNames: ['ann', 'bob'],
        mentionLabels: {'ann': 'Annie Lee'},
        selfName: 'ann',
      ),
    );

    expect(
      find.textContaining('ask @Annie Lee, not', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('@ann', findRichText: true), findsOneWidget);
    expect(find.textContaining('@bob', findRichText: true), findsOneWidget);
  });
}
