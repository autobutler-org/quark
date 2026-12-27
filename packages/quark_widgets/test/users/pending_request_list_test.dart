import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Account requests on the Users page (#1908): each row approves or denies the
/// one account it names.
void main() {
  const requests = [
    UserAccountItem(username: 'bob', status: UserAccountStatus.pending),
    UserAccountItem(username: 'cy', status: UserAccountStatus.pending),
  ];

  for (final (description, list, shown, hidden) in [
    (
      'shows a spinner while loading and no rows',
      const PendingRequestList(requests: requests, isLoading: true),
      find.byType(QuarkLoader),
      [
        find.byKey(const ValueKey('request_row_bob')),
        find.text('No requests waiting'),
      ],
    ),
    (
      'renders the error the caller handed it',
      const PendingRequestList(requests: requests, error: 'Nope.'),
      find.text('Nope.'),
      [find.byKey(const ValueKey('request_row_bob'))],
    ),
    (
      'says so when nobody is waiting',
      const PendingRequestList(requests: []),
      find.text('No requests waiting'),
      [find.byType(QuarkLoader)],
    ),
  ]) {
    testWidgets(description, (tester) async {
      await pumpAt(tester, list);

      expect(shown, findsOneWidget);
      for (final finder in hidden) {
        expect(finder, findsNothing);
      }
    });
  }

  testBothViewports('approves and denies the request that was tapped', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      PendingRequestList(
        requests: requests,
        onApprove: (u) => events.add('approve $u'),
        onDeny: (u) => events.add('deny $u'),
      ),
      size: size,
    );

    for (final request in requests) {
      final name = request.username;
      expect(find.byKey(ValueKey('request_row_$name')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('request_approve_bob')));
    await tester.tap(find.byKey(const ValueKey('request_deny_cy')));
    await tester.pump();

    expect(events, ['approve bob', 'deny cy']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a request in flight shows progress instead of buttons', (
    tester,
  ) async {
    await pumpAt(
      tester,
      PendingRequestList(
        requests: requests,
        busyUsernames: const {'bob'},
        onApprove: (_) {},
        onDeny: (_) {},
      ),
    );

    expect(find.byKey(const ValueKey('request_approve_bob')), findsNothing);
    expect(find.byKey(const ValueKey('request_approve_cy')), findsOneWidget);
  });

  testWidgets('no callbacks leaves the buttons disabled', (tester) async {
    await pumpAt(tester, const PendingRequestList(requests: requests));

    final approve = tester.widget<FilledButton>(
      find.byKey(const ValueKey('request_approve_bob')),
    );
    expect(approve.onPressed, isNull);
  });

  testBothViewports('survives a long name and a long list', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PendingRequestList(
          requests: [
            for (var i = 0; i < 60; i++)
              UserAccountItem(
                username: 'request$i${'x' * 24}',
                status: UserAccountStatus.pending,
              ),
          ],
          onApprove: (_) {},
          onDeny: (_) {},
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  testLargeText('the whole name shows beside or above the buttons', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PendingRequestList(
        requests: const [
          UserAccountItem(
            username: 'grandma.rose',
            status: UserAccountStatus.pending,
          ),
        ],
        onApprove: (_) {},
        onDeny: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    final name = find.text('grandma.rose');
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: name, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    final rect = tester.getRect(name);
    for (final button in ['deny', 'approve']) {
      final other = tester.getRect(
        find.byKey(ValueKey('request_${button}_grandma.rose')),
      );
      expect(rect.overlaps(other), isFalse, reason: button);
      expect(other.right, lessThanOrEqualTo(size.width), reason: button);
    }
  });
}
