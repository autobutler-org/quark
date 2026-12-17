import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The card above the chat composer suggesting that repeated quote-replies
/// continue in a side conversation (#4435).
void main() {
  const suggestion = ChatBranchSuggestionItem(
    rootMessageId: '12',
    rootAuthorName: 'Ada',
    replyCount: 3,
    rootPreview: 'The **sink** is leaking',
  );

  testBothViewports('renders cleanly, meets tap targets, and fires callbacks', (
    tester,
    size,
  ) async {
    var accepted = 0;
    var dismissed = 0;
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkBranchSuggestionBar(
          suggestion: suggestion,
          onAccept: () => accepted++,
          onDismiss: () => dismissed++,
        ),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('branch_suggestion_12')), findsOneWidget);
    expect(
      find.text('Move these replies to a side conversation?'),
      findsOneWidget,
    );
    expect(
      find.textContaining('3 replies to Ada: "The sink is leaking".'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);

    await tester.tap(find.byKey(const ValueKey('branch_suggestion_accept_12')));
    expect(accepted, 1);
    expect(dismissed, 0);

    await tester.tap(
      find.byKey(const ValueKey('branch_suggestion_dismiss_12')),
    );
    expect(accepted, 1);
    expect(dismissed, 1);
  });

  testBothViewports('handles long preview text without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkBranchSuggestionBar(
          suggestion: ChatBranchSuggestionItem(
            rootMessageId: '99',
            rootAuthorName: 'Alexandra',
            replyCount: 5,
            rootPreview: 'The sink is leaking under the kitchen cabinet ' * 10,
          ),
          onAccept: () {},
          onDismiss: () {},
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('uses active-reply title and handles empty preview', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkBranchSuggestionBar(
        suggestion: const ChatBranchSuggestionItem(
          rootMessageId: '7',
          rootAuthorName: 'Bob',
          replyCount: 2,
          isFromActiveReply: true,
        ),
        onAccept: () {},
        onDismiss: () {},
      ),
    );

    expect(find.text('Continue in a side conversation?'), findsOneWidget);
    expect(
      find.text(
        '2 replies to Bob. New replies stay together without crowding the '
        'channel.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('value equality compares every field', (tester) async {
    const a = ChatBranchSuggestionItem(
      rootMessageId: '1',
      rootAuthorName: 'Ada',
      replyCount: 3,
      rootPreview: 'Hi',
    );
    const b = ChatBranchSuggestionItem(
      rootMessageId: '1',
      rootAuthorName: 'Ada',
      replyCount: 3,
      rootPreview: 'Hi',
    );
    const c = ChatBranchSuggestionItem(
      rootMessageId: '1',
      rootAuthorName: 'Ada',
      replyCount: 4,
      rootPreview: 'Hi',
    );
    expect(a, equals(b));
    expect(a.hashCode, equals(b.hashCode));
    expect(a, isNot(equals(c)));
  });

  testWidgets('renders statically with reduced motion enabled', (tester) async {
    reduceMotion(tester);
    await pumpAt(
      tester,
      QuarkBranchSuggestionBar(
        suggestion: suggestion,
        onAccept: () {},
        onDismiss: () {},
      ),
    );
    expect(find.byKey(const ValueKey('branch_suggestion_12')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
