import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// A message's short preview (#5366), on its own and everywhere chat shows
/// one.
void main() {
  const text = 'look :our-dog: at :a-stranger:';
  final picture = find.byType(ChatHouseholdEmojiImage);
  final at = DateTime(2026, 9, 23, 9);

  ChatMessageItem message({ChatQuoteItem? quote, ChatBranchItem? branch}) =>
      ChatMessageItem(
        id: 'm1',
        authorId: 'ada',
        authorName: 'Ada',
        sentAt: at,
        body: quote == null ? text : 'yes',
        quote: quote,
        branch: branch,
      );

  testBothViewports('draws each known name, and leaves the rest as text', (
    tester,
    size,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(
      tester,
      ChatPreviewText(text, householdEmoji: household),
      size: size,
    );
    expect(picture, findsOneWidget);
    expect(find.textContaining('at :a-stranger:'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('our-dog')), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testBothViewports('stays on its one line, cut with an ellipsis', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ChatPreviewText(':our-dog: hi ' * 60, householdEmoji: household),
      size: size,
    );
    final line = tester.renderObject<RenderParagraph>(
      find.byType(RichText).first,
    );
    expect(line.didExceedMaxLines, isTrue);
    expect(line.size.width, lessThanOrEqualTo(size.width));
    expect(tester.takeException(), isNull);
  });

  // Each place, given the emoji and without them.
  final places =
      <String, Widget Function(Map<String, ImageProvider> householdEmoji)>{
        'the channel list': (emoji) => QuarkChannelList(
          serverName: 'Home',
          channels: const [
            ChatChannelItem(id: '1', name: 'general', preview: text),
          ],
          householdEmoji: emoji,
        ),
        'a quote': (emoji) => QuarkMessageList(
          messages: [
            message(
              quote: const ChatQuoteItem(
                messageId: 'm0',
                authorName: 'Bob',
                text: text,
              ),
            ),
          ],
          householdEmoji: emoji,
        ),
        'the saved list': (emoji) => QuarkSavedMessageList(
          saved: [
            ChatSavedItem(
              messageId: '1',
              channelId: '1',
              channelName: '#general',
              sentAt: at,
              line: text,
            ),
          ],
          onOpen: (_) {},
          householdEmoji: emoji,
        ),
        'the side conversation list': (emoji) => QuarkBranchList(
          branches: [
            message(branch: ChatBranchItem(replyCount: 2, lastReplyAt: at)),
          ],
          quietBefore: DateTime(2020),
          onOpen: (_) {},
          householdEmoji: emoji,
        ),
        'the composer bar': (emoji) => QuarkComposerContextBar(
          icon: QuarkIcons.reply,
          title: 'Replying to Ada',
          text: text,
          onCancel: () {},
          householdEmoji: emoji,
        ),
        'a waiting message': (emoji) => ChatOutboxRow(
          item: const ChatOutboxItem(
            id: '1',
            text: text,
            state: ChatOutboxItemState.queued,
          ),
          householdEmoji: emoji,
        ),
        'the side conversation suggestion': (emoji) => QuarkBranchSuggestionBar(
          suggestion: const ChatBranchSuggestionItem(
            rootMessageId: '1',
            rootAuthorName: 'Ada',
            replyCount: 3,
            rootPreview: text,
          ),
          onAccept: () {},
          onDismiss: () {},
          householdEmoji: emoji,
        ),
      };
  for (final MapEntry(key: place, value: build) in places.entries) {
    testBothViewports('$place draws it, no taller for it', (
      tester,
      size,
    ) async {
      Future<double> height(Map<String, ImageProvider> emoji) async {
        await pumpAt(tester, build(emoji), size: size);
        expect(tester.takeException(), isNull);
        return tester
            .getSize(
              find
                  .ancestor(
                    of: find.byType(ChatPreviewText),
                    matching: find.byWidgetPredicate(
                      (w) => w is ListTile || w is Column || w is Row,
                    ),
                  )
                  .first,
            )
            .height;
      }

      final asText = await height(const {});
      expect(picture, findsNothing);
      expect(await height(household), asText);
      expect(picture, findsOneWidget);
    });
  }

  testBothViewports('a side conversation draws it in its title and parent', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkBranchPanel(
        parent: message(),
        messages: const SizedBox(),
        onClose: () {},
        householdEmoji: household,
      ),
      size: size,
    );
    for (final part in ['branch_panel_title', 'branch_panel_parent']) {
      expect(
        find.descendant(of: find.byKey(ValueKey(part)), matching: picture),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
  });
}
