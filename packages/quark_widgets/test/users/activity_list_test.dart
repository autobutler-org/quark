import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The activity list behind Account activity and the admin Activity log
/// (#5448). The parts worth guarding are that a long sentence wraps instead
/// of overflowing a phone, and that older events are only offered when there
/// are some.
void main() {
  const items = [
    ActivityItem(
      id: 7,
      icon: QuarkIcons.lock_outline,
      text: 'Your password was changed.',
      when: '5 minutes ago',
    ),
    ActivityItem(
      id: 3,
      icon: QuarkIcons.person_outline,
      text:
          'Alexandria changed who can open your folder Home › Documents › '
          'Taxes › 2026 › Receipts and statements.',
      when: '2 days ago',
      detail: 'Reason: helping with the tax return',
    ),
  ];

  testWidgets('shows a spinner while loading and no rows', (tester) async {
    await pumpAt(tester, const ActivityList(items: items, isLoading: true));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_row_7')), findsNothing);
  });

  testWidgets('shows the error in place of the rows', (tester) async {
    await pumpAt(
      tester,
      const ActivityList(items: items, error: "Couldn't load your activity."),
    );

    expect(find.text("Couldn't load your activity."), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_row_7')), findsNothing);
  });

  testWidgets('says so when there is nothing', (tester) async {
    await pumpAt(
      tester,
      const ActivityList(items: [], emptyHeadline: 'No activity yet'),
    );

    expect(find.text('No activity yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_show_older')), findsNothing);
  });

  testBothViewports('renders each event whole, with no overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(child: ActivityList(items: items)),
      size: size,
    );

    expect(find.byKey(const ValueKey('activity_row_7')), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_row_3')), findsOneWidget);
    expect(find.text('Your password was changed.'), findsOneWidget);
    expect(find.text('5 minutes ago'), findsOneWidget);
    expect(find.text('Reason: helping with the tax return'), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_show_older')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Show older asks for the next page', (tester) async {
    var asked = 0;
    await pumpAt(
      tester,
      ActivityList(items: items, hasMore: true, onShowOlder: () => asked++),
    );

    await tester.tap(find.byKey(const ValueKey('activity_show_older')));
    expect(asked, 1);
  });

  testWidgets('a page on its way replaces Show older with a spinner', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const ActivityList(items: items, hasMore: true, isLoadingMore: true),
    );

    expect(find.byKey(const ValueKey('activity_show_older')), findsNothing);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_row_7')), findsOneWidget);
  });
}
