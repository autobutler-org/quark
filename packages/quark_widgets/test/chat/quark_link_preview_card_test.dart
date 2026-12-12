import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A 1x1 PNG.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// The card a web address in a chat message gets (#4637): the page's title,
/// its site and the real host, its picture from the message's own bytes, and
/// a tap that opens the address.
void main() {
  final preview = ChatLinkPreviewItem(
    url: Uri.parse('https://news.example.com/story/42'),
    title: 'A story worth reading',
    siteName: 'Example News',
    description: 'What happened, and why it matters.',
    image: _pixel,
  );

  testBothViewports('draws the title, site, host and picture, and opens', (
    tester,
    size,
  ) async {
    var opened = 0;
    await pumpAt(
      tester,
      QuarkLinkPreviewCard(id: '7', preview: preview, onOpen: () => opened++),
      size: size,
    );

    expect(find.text('A story worth reading'), findsOneWidget);
    expect(find.text('Example News · news.example.com'), findsOneWidget);
    expect(find.text('What happened, and why it matters.'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byKey(const ValueKey('link_preview_remove_7')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('link_preview_7')));
    expect(opened, 1);
  });

  testBothViewports('a very long title stays within two lines and the card', (
    tester,
    size,
  ) async {
    final long = 'An extraordinarily long headline ' * 30;
    await pumpAt(
      tester,
      QuarkLinkPreviewCard(
        id: '7',
        preview: ChatLinkPreviewItem(
          url: Uri.parse('https://example.com/a'),
          title: long,
          siteName: 'A site whose name goes on and on ' * 10,
          description: 'More words than fit. ' * 40,
          image: _pixel,
        ),
        onRemove: () {},
      ),
      size: size,
    );

    final title = tester.widget<Text>(find.text(long));
    expect(title.maxLines, 2);
    expect(title.overflow, TextOverflow.ellipsis);
    expect(
      tester
          .getSize(
            find
                .descendant(
                  of: find.byType(QuarkLinkPreviewCard),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          )
          .width,
      lessThanOrEqualTo(QuarkLinkPreviewCard.maxWidth),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('always names the real host, whatever the page calls itself', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkLinkPreviewCard(
        id: '7',
        preview: ChatLinkPreviewItem(
          url: Uri.parse('https://phish.example.net/login'),
          title: 'Your Bank: sign in',
          siteName: 'Your Bank',
        ),
      ),
    );
    expect(find.text('Your Bank · phish.example.net'), findsOneWidget);
  });

  testWidgets('with no title or site shows the host for both', (tester) async {
    await pumpAt(
      tester,
      QuarkLinkPreviewCard(
        id: '7',
        preview: ChatLinkPreviewItem(url: Uri.parse('https://example.com/')),
      ),
    );
    expect(find.text('example.com'), findsNWidgets(2));
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('page text is plain, never Markdown or a mention', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkLinkPreviewCard(
        id: '7',
        preview: ChatLinkPreviewItem(
          url: Uri.parse('https://example.com/'),
          title: '**@everyone** [click](https://evil.example)',
        ),
      ),
    );
    const raw = '**@everyone** [click](https://evil.example)';
    final title = tester.widget<Text>(find.text(raw));
    // A plain string, with no spans that could style or link any of it.
    expect(title.data, raw);
    expect(title.textSpan, isNull);
  });

  testWidgets('the x removes it', (tester) async {
    var removed = 0;
    await pumpAt(
      tester,
      QuarkLinkPreviewCard(
        id: 'composer',
        preview: preview,
        onRemove: () => removed++,
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('link_preview_remove_composer')),
    );
    expect(removed, 1);
    await expectTapTargetGuidelines(tester);
  });
}
