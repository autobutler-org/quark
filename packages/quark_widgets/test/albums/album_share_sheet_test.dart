import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'renders notice, add form, and shared list without overflow',
    (tester, size) async {
      await pumpAt(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: AlbumShareSheet(
              shares: const [
                AlbumShareEntry(
                  userId: 2,
                  username: 'bob',
                  role: AlbumShareRole.viewer,
                ),
                AlbumShareEntry(
                  userId: 3,
                  username: 'carol',
                  role: AlbumShareRole.contributor,
                ),
              ],
              people: const [
                AlbumSharePerson(id: 4, username: 'dave'),
                AlbumSharePerson(id: 5, username: 'ellen'),
              ],
              onShare: (_, _) {},
              onRevoke: (_) {},
            ),
          ),
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('album_share_notice')), findsOneWidget);
      expect(
        find.text(
          'People you share this album with will see every photo in it.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('album_share_row_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('album_share_row_3')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('album_share_revoke_2')),
        findsOneWidget,
      );
    },
  );

  testWidgets('defaults to viewer and allows explicit contributor choice', (
    tester,
  ) async {
    final shared = <(int, AlbumShareRole)>[];
    final revoked = <int>[];

    await pumpAt(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          child: AlbumShareSheet(
            shares: const [
              AlbumShareEntry(
                userId: 2,
                username: 'bob',
                role: AlbumShareRole.viewer,
              ),
            ],
            people: const [AlbumSharePerson(id: 4, username: 'dave')],
            onShare: (person, role) => shared.add((person.id, role)),
            onRevoke: (entry) => revoked.add(entry.userId),
          ),
        ),
      ),
    );

    // Submit with default view-only role.
    await tester.tap(find.byKey(const ValueKey('album_share_submit')));
    await tester.pump();
    expect(shared, [(4, AlbumShareRole.viewer)]);

    // Explicitly pick contributor and submit again.
    await tester.tap(
      find.byKey(const ValueKey('album_share_role_choice_contributor')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('album_share_submit')));
    await tester.pump();
    expect(shared, [
      (4, AlbumShareRole.viewer),
      (4, AlbumShareRole.contributor),
    ]);

    // Stop sharing with Bob.
    await tester.tap(find.byKey(const ValueKey('album_share_revoke_2')));
    await tester.pump();
    expect(revoked, [2]);
  });

  testWidgets('shows loading, error, and empty states', (tester) async {
    await pumpAt(
      tester,
      Scaffold(
        body: AlbumShareSheet(
          shares: const [],
          people: const [],
          isLoading: true,
          onShare: (_, _) {},
          onRevoke: (_) {},
        ),
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(
      tester,
      Scaffold(
        body: AlbumShareSheet(
          shares: const [],
          people: const [],
          error: 'Could not load sharing.',
          onShare: (_, _) {},
          onRevoke: (_) {},
        ),
      ),
    );
    expect(find.text('Could not load sharing.'), findsOneWidget);
    expect(find.byKey(const ValueKey('album_share_empty')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('album_share_no_more_people')),
      findsOneWidget,
    );
  });
}
