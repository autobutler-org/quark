import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/album_share_controller.dart';
import 'package:quark/models/album_share.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('loads shares and filters available household people', () async {
    final now = DateTime.utc(2026, 12, 24);
    var currentShares = [
      AlbumShare(
        userId: 2,
        username: 'bob',
        role: AlbumShareRole.viewer,
        createdAt: now,
      ),
    ];

    final controller = AlbumShareController(
      albumId: 10,
      selfUsername: 'alice',
      listShares: (_) async => AlbumShares(albumId: 10, shares: currentShares),
      listPrincipals: () async => const SharePrincipals(
        users: [
          ShareUser(id: 1, username: 'alice'),
          ShareUser(id: 2, username: 'bob'),
          ShareUser(id: 3, username: 'carol'),
        ],
        groups: [ShareGroup(id: 1, name: 'everyone', builtin: true)],
      ),
      setShare: (albumId, {required userId, String role = 'viewer'}) async {
        final username = userId == 3 ? 'carol' : 'bob';
        currentShares = [
          for (final s in currentShares)
            if (s.userId != userId) s,
          AlbumShare(
            userId: userId,
            username: username,
            role: AlbumShareRole.fromApi(role),
            createdAt: now,
          ),
        ];
        return AlbumShares(albumId: albumId, shares: currentShares);
      },
      revokeShare: (albumId, {required userId}) async {
        currentShares = [
          for (final s in currentShares)
            if (s.userId != userId) s,
        ];
        return AlbumShares(albumId: albumId, shares: currentShares);
      },
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.hasLoaded, isTrue);
    expect(controller.error, isNull);
    expect(controller.shares.map((s) => (s.userId, s.role)).toList(), [
      (2, AlbumShareRole.viewer),
    ]);
    // Alice (owner) and Bob (already shared) are excluded; Carol is available.
    expect(controller.availablePeople.map((p) => p.username).toList(), [
      'carol',
    ]);

    // Share with Carol as contributor.
    expect(await controller.share(3, AlbumShareRole.contributor), isNull);
    expect(controller.shares.length, 2);
    expect(controller.availablePeople, isEmpty);

    // Stop sharing with Bob.
    expect(await controller.revoke(2), isNull);
    expect(controller.shares.map((s) => s.username).toList(), ['carol']);
    expect(controller.availablePeople.map((p) => p.username).toList(), ['bob']);
  });

  test('reports errors from load and mutations', () async {
    final controller = AlbumShareController(
      albumId: 10,
      listShares: (_) async => throw Exception('offline'),
      listPrincipals: () async => const SharePrincipals(),
      setShare: (_, {required userId, String role = 'viewer'}) async =>
          throw Exception('refused'),
      revokeShare: (_, {required userId}) async => throw Exception('refused'),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.error, isNotNull);
    expect(await controller.share(2, AlbumShareRole.viewer), isNotNull);
    expect(await controller.revoke(2), isNotNull);
  });
}
