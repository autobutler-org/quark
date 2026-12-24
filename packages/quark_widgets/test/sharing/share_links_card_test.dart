import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const activeLink = ShareLinkItem(
    id: 1,
    url: 'https://quark.local/s/tok1',
    name: 'Summer Photos',
    location: 'users/ada/Summer Photos',
    isDir: true,
    expiryText: 'Expires in 6 days',
    accessCount: 2,
  );
  const expiredLink = ShareLinkItem(
    id: 2,
    url: 'https://quark.local/s/tok2',
    name: 'recipes.pdf',
    location: 'users/ada/recipes.pdf',
    hasPassword: true,
    expiryText: 'Expired',
    isExpired: true,
    accessCount: 1,
    createdBy: 'bob',
  );

  testBothViewports('renders active and expired links without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ShareLinksCard(
            links: const [activeLink, expiredLink],
            onCopy: (_) async {},
            onExtend: (_, _) {},
            onRevoke: (_) {},
            onRefresh: () {},
          ),
        ),
      ),
      size: size,
    );

    expect(find.text('Share links'), findsOneWidget);
    expect(find.text('Summer Photos'), findsOneWidget);
    expect(find.text('Expires in 6 days'), findsOneWidget);
    expect(find.text('recipes.pdf'), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
    expect(
      find.text('Password protected · Opened 1 time · Created by bob'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('invokes extend and revoke callbacks', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          child: ShareLinksCard(
            links: const [activeLink, expiredLink],
            onCopy: (url) async => events.add('copy:$url'),
            onExtend: (id, expiry) => events.add('extend:$id:${expiry.name}'),
            onRevoke: (id) => events.add('revoke:$id'),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('share_link_extend_1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('share_link_extend_1_thirtyDays')),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('share_link_revoke_2')));
    await tester.pumpAndSettle();

    expect(events, ['extend:1:thirtyDays', 'revoke:2']);
  });

  testWidgets('renders empty, loading, and error states', (tester) async {
    await pumpAt(
      tester,
      Scaffold(
        body: ShareLinksCard(
          links: const [],
          isLoading: true,
          onCopy: (_) async {},
          onExtend: (_, _) {},
          onRevoke: (_) {},
        ),
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(
      tester,
      Scaffold(
        body: ShareLinksCard(
          links: const [],
          error: "Couldn't load share links.",
          onCopy: (_) async {},
          onExtend: (_, _) {},
          onRevoke: (_) {},
        ),
      ),
    );
    expect(find.text("Couldn't load share links."), findsOneWidget);

    await pumpAt(
      tester,
      Scaffold(
        body: ShareLinksCard(
          links: const [],
          onCopy: (_) async {},
          onExtend: (_, _) {},
          onRevoke: (_) {},
        ),
      ),
    );
    expect(find.textContaining('No share links yet'), findsOneWidget);
  });
}
