import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The share sheet (#1911). Worth guarding: inherited access never offers a
/// control, owner rows follow canGrantOwner, a locked row stays read-only for
/// a manager, and a sheet without canManage changes nothing.
void main() {
  const everyone = PrincipalItem(
    kind: PrincipalKind.group,
    id: 1,
    name: 'everyone',
    isBuiltin: true,
  );
  const family = PrincipalItem(
    kind: PrincipalKind.group,
    id: 2,
    name: 'Family',
  );
  const ada = PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada');
  const bob = PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob');
  const principals = [everyone, family, ada, bob];
  const grants = [
    GrantItem(principal: everyone, level: AccessLevel.read),
    GrantItem(principal: ada, level: AccessLevel.owner),
    GrantItem(principal: bob, level: AccessLevel.write),
    GrantItem(
      principal: family,
      level: AccessLevel.write,
      inheritedFrom: 'Shared',
    ),
    GrantItem(
      principal: bob,
      level: AccessLevel.owner,
      inheritedFrom: 'Shared',
    ),
  ];

  Widget sheet({
    List<GrantItem> grants = grants,
    bool canManage = true,
    bool canGrantOwner = true,
    Set<String> lockedKeys = const {},
    Set<String> busyKeys = const {},
    bool isLoading = false,
    String? error,
    List<String>? events,
  }) => ShareSheet(
    grants: grants,
    principals: principals,
    canManage: canManage,
    canGrantOwner: canGrantOwner,
    lockedKeys: lockedKeys,
    busyKeys: busyKeys,
    isLoading: isLoading,
    error: error,
    onAdd: (p, level) => events?.add('add ${p.keySuffix} ${level.name}'),
    onSetLevel: (p, level) => events?.add('level ${p.keySuffix} ${level.name}'),
    onRevoke: (p) => events?.add('revoke ${p.keySuffix}'),
  );

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> tapKey(WidgetTester tester, String value) async {
    await tester.ensureVisible(key(value));
    await tester.pumpAndSettle();
    await tester.tap(key(value));
    await tester.pumpAndSettle();
  }

  VoidCallback? revokeOf(WidgetTester tester, String suffix) =>
      tester.widget<IconButton>(key('share_revoke_$suffix')).onPressed;

  bool levelMenuEnabled(WidgetTester tester, String suffix) => tester
      .widget<PopupMenuButton<AccessLevel>>(key('share_level_$suffix'))
      .enabled;

  testWidgets('shows a spinner while loading and nothing else', (tester) async {
    await pumpInSheet(tester, sheet(isLoading: true));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(key('share_grant_user_1'), findsNothing);
    expect(key('share_add_submit'), findsNothing);
  });

  testBothViewports('a load that failed shows only its reason', (
    tester,
    size,
  ) async {
    await pumpInSheet(
      tester,
      sheet(
        grants: const [],
        canManage: false,
        error: 'Only the owner or an admin can change sharing.',
      ),
      size: size,
    );

    expect(
      find.text('Only the owner or an admin can change sharing.'),
      findsOneWidget,
    );
    expect(find.text('Who has access'), findsNothing);
    expect(key('principal_search'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'lists access set on the item, then inherited access with its folder',
    (tester, size) async {
      await pumpInSheet(tester, sheet(), size: size);

      for (final suffix in ['group_1', 'user_1', 'user_2']) {
        expect(key('share_grant_$suffix'), findsOneWidget, reason: suffix);
      }
      expect(key('share_inherited_group_2'), findsOneWidget);
      expect(key('share_inherited_user_2'), findsOneWidget);
      expect(find.text('Can edit · From Shared'), findsOneWidget);
      expect(find.text('Owner · From Shared'), findsOneWidget);
      expect(find.text('Every account'), findsWidgets);
      expect(
        tester.getTopLeft(find.text('Who has access')).dy,
        lessThan(tester.getTopLeft(find.text('Inherited access')).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('inherited access offers no control at all', (tester) async {
    await pumpInSheet(tester, sheet());

    for (final suffix in ['group_2', 'user_2']) {
      expect(
        find.descendant(
          of: key('share_inherited_$suffix'),
          matching: find.byType(IconButton),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: key('share_inherited_$suffix'),
          matching: find.byType(PopupMenuButton<AccessLevel>),
        ),
        findsNothing,
      );
    }
    expect(key('share_revoke_group_2'), findsNothing);
    expect(key('share_level_group_2'), findsNothing);
  });

  testWidgets('reports a level change and a removal with who for', (
    tester,
  ) async {
    final events = <String>[];
    await pumpInSheet(tester, sheet(events: events));

    await tapKey(tester, 'share_level_user_2');
    await tester.tap(key('share_level_user_2_read'));
    await tester.pumpAndSettle();
    await tapKey(tester, 'share_revoke_group_1');

    expect(events, ['level user_2 read', 'revoke group_1']);
  });

  testWidgets('owner is only on offer with canGrantOwner', (tester) async {
    await pumpInSheet(tester, sheet(canGrantOwner: false));

    expect(key('share_add_level_owner'), findsNothing);
    expect(levelMenuEnabled(tester, 'user_1'), isFalse);
    expect(revokeOf(tester, 'user_1'), isNull);
    await tapKey(tester, 'share_level_user_2');
    expect(key('share_level_user_2_write'), findsOneWidget);
    expect(key('share_level_user_2_owner'), findsNothing);
    await tester.tap(key('share_level_user_2_write'));
    await tester.pumpAndSettle();

    await pumpInSheet(tester, sheet());

    expect(key('share_add_level_owner'), findsOneWidget);
    expect(levelMenuEnabled(tester, 'user_1'), isTrue);
    await tapKey(tester, 'share_level_user_2');
    expect(key('share_level_user_2_owner'), findsOneWidget);
  });

  testWidgets('a locked row stays read-only for a manager', (tester) async {
    await pumpInSheet(tester, sheet(lockedKeys: const {'user_1'}));

    expect(levelMenuEnabled(tester, 'user_1'), isFalse);
    expect(revokeOf(tester, 'user_1'), isNull);
    expect(levelMenuEnabled(tester, 'user_2'), isTrue);
    expect(revokeOf(tester, 'user_2'), isNotNull);
  });

  testWidgets('without canManage the sheet changes nothing', (tester) async {
    await pumpInSheet(tester, sheet(canManage: false));

    expect(key('principal_search'), findsNothing);
    expect(key('share_add_submit'), findsNothing);
    for (final suffix in ['group_1', 'user_1', 'user_2']) {
      expect(levelMenuEnabled(tester, suffix), isFalse, reason: suffix);
      expect(revokeOf(tester, suffix), isNull, reason: suffix);
    }
  });

  testWidgets('a row with a change in flight shows progress', (tester) async {
    await pumpInSheet(tester, sheet(busyKeys: const {'user_2'}));

    expect(key('share_revoke_user_2'), findsNothing);
    expect(
      find.descendant(
        of: key('share_grant_user_2'),
        matching: find.byType(QuarkLoader),
      ),
      findsOneWidget,
    );
  });

  testWidgets('shares with the picked group at the chosen level', (
    tester,
  ) async {
    final events = <String>[];
    await pumpInSheet(tester, sheet(events: events));

    expect(
      tester.widget<FilledButton>(key('share_add_submit')).onPressed,
      isNull,
      reason: 'nothing picked yet',
    );
    await tapKey(tester, 'principal_option_group_2');
    await tapKey(tester, 'share_add_level_write');
    await tapKey(tester, 'share_add_submit');

    expect(events, ['add group_2 write']);
  });

  testWidgets('the share button waits while that share is out', (tester) async {
    final events = <String>[];
    await pumpInSheet(tester, sheet(events: events));
    await tapKey(tester, 'principal_option_user_2');

    await pumpInSheet(
      tester,
      sheet(events: events, busyKeys: const {'user_2'}),
    );

    expect(
      tester.widget<FilledButton>(key('share_add_submit')).onPressed,
      isNull,
    );
    expect(
      find.descendant(
        of: key('share_add_submit'),
        matching: find.byType(QuarkLoader),
      ),
      findsOneWidget,
    );
  });

  testWidgets('says so when nothing is set on the item itself', (tester) async {
    await pumpInSheet(
      tester,
      sheet(
        grants: const [
          GrantItem(
            principal: family,
            level: AccessLevel.read,
            inheritedFrom: 'Shared',
          ),
        ],
      ),
    );

    expect(find.text('No one has access set on this item'), findsOneWidget);
    expect(key('share_inherited_group_2'), findsOneWidget);
  });

  testWidgets('every icon control names itself', (tester) async {
    await pumpInSheet(tester, sheet());

    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull, reason: 'an icon alone says nothing');
    }
    for (final menu in tester.widgetList<PopupMenuButton<AccessLevel>>(
      find.byType(PopupMenuButton<AccessLevel>),
    )) {
      expect(menu.tooltip, isNotNull);
    }
  });

  testBothViewports('survives long names and many grants', (
    tester,
    size,
  ) async {
    await pumpInSheet(
      tester,
      ShareSheet(
        grants: [
          for (var i = 0; i < 40; i++)
            GrantItem(
              principal: PrincipalItem(
                kind: i.isEven ? PrincipalKind.user : PrincipalKind.group,
                id: i,
                name: 'name $i ${'x' * 80}',
              ),
              level: AccessLevel.values[i % 3],
              inheritedFrom: i % 4 == 0 ? 'Folder ${'y' * 80}' : null,
            ),
        ],
        principals: principals,
        canManage: true,
        canGrantOwner: true,
        error: 'That did not work. ' * 10,
        onAdd: (_, _) {},
        onSetLevel: (_, _) {},
        onRevoke: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  group('helper copy (#2475)', () {
    String textOf(WidgetTester tester, String value) =>
        tester.widget<Text>(key(value)).data!;

    testBothViewports('the form explains the chosen level', (
      tester,
      size,
    ) async {
      await pumpInSheet(tester, sheet(), size: size);

      expect(
        textOf(tester, 'share_add_level_help'),
        AccessLevel.read.description,
      );
      for (final level in [AccessLevel.write, AccessLevel.owner]) {
        await tapKey(tester, 'share_add_level_${level.name}');
        expect(textOf(tester, 'share_add_level_help'), level.description);
      }
      expect(tester.takeException(), isNull);
    });

    testBothViewports('the form explains a built-in group only when picked', (
      tester,
      size,
    ) async {
      await pumpInSheet(tester, sheet(), size: size);

      expect(key('share_add_everyone_help'), findsNothing);
      await tapKey(tester, 'principal_option_group_1');
      expect(
        textOf(tester, 'share_add_everyone_help'),
        allOf(contains('everyone'), contains('every account')),
      );
      await tapKey(tester, 'principal_option_group_2');
      expect(key('share_add_everyone_help'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('inherited access says where to change it', (
      tester,
      size,
    ) async {
      await pumpInSheet(tester, sheet(), size: size);

      expect(textOf(tester, 'share_inherited_help'), contains('folder'));
      expect(
        tester.getTopLeft(key('share_inherited_help')).dy,
        greaterThan(tester.getTopLeft(find.text('Inherited access')).dy),
      );
      expect(
        tester.getTopLeft(key('share_inherited_help')).dy,
        lessThan(tester.getTopLeft(key('share_inherited_group_2')).dy),
      );

      await pumpInSheet(
        tester,
        sheet(
          grants: const [GrantItem(principal: ada, level: AccessLevel.owner)],
        ),
        size: size,
      );

      expect(key('share_inherited_help'), findsNothing);
    });

    testBothViewports('each level menu entry says what the level allows', (
      tester,
      size,
    ) async {
      await pumpInSheet(tester, sheet(), size: size);
      await tapKey(tester, 'share_level_user_2');

      for (final level in AccessLevel.values) {
        final entry = key('share_level_user_2_${level.name}');
        expect(
          find.descendant(of: entry, matching: find.text(level.label)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: entry, matching: find.text(level.description)),
          findsOneWidget,
        );
        final rect = tester.getRect(entry);
        expect(rect.left, greaterThanOrEqualTo(0), reason: level.name);
        expect(rect.right, lessThanOrEqualTo(size.width), reason: level.name);
      }
      expect(tester.takeException(), isNull);
    });
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: error text reads in the error color', (tester) async {
      await pumpInSheet(tester, sheet(error: 'Nope.'), brightness: brightness);

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.text('Nope.')).style?.color,
        tokens.error,
      );
    });
  }

  group('sharing permission sets (#2422)', () {
    const member = {
      ChatPermission.readMessages,
      ChatPermission.sendMessages,
      ChatPermission.addReactions,
      ChatPermission.attachFiles,
    };
    final channelGrants = [
      const GrantItem(principal: everyone, permissions: member),
      const GrantItem(
        principal: bob,
        permissions: {ChatPermission.manageMembers},
      ),
      GrantItem(principal: ada, permissions: ChatPermission.values.toSet()),
    ];

    Widget channelSheet({
      Set<ChatPermission>? held,
      Set<String> lockedKeys = const {},
      List<String>? events,
    }) => ShareSheet(
      grants: channelGrants,
      principals: principals,
      canManage: true,
      lockedKeys: lockedKeys,
      heldPermissions: held ?? ChatPermission.values.toSet(),
      onAddPermissions: (p, set) =>
          events?.add('add ${p.keySuffix} ${set.map((e) => e.id).join(',')}'),
      onSetPermissions: (p, set) =>
          events?.add('set ${p.keySuffix} ${set.map((e) => e.id).join(',')}'),
      onRevoke: (p) => events?.add('revoke ${p.keySuffix}'),
    );

    testBothViewports('rows show their preset or Custom, with a picker', (
      tester,
      size,
    ) async {
      await pumpInSheet(tester, channelSheet(), size: size);

      expect(find.text('Members'), findsOneWidget);
      expect(find.text('Member · Every account'), findsOneWidget);
      expect(key('share_perms_user_2_preset_custom'), findsOneWidget);
      expect(key('share_level_user_2'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a preset change sets, clearing the last box revokes', (
      tester,
    ) async {
      final events = <String>[];
      await pumpInSheet(tester, channelSheet(events: events));

      await tapKey(tester, 'share_perms_group_1_preset_viewer');
      await tapKey(tester, 'share_perms_user_2_manage_members');

      expect(events, ['set group_1 read_messages', 'revoke user_2']);
    });

    testWidgets('the form adds a Member unless told otherwise', (tester) async {
      final events = <String>[];
      await pumpInSheet(tester, channelSheet(events: events));

      await tester.enterText(key('principal_search'), 'Family');
      await tester.pumpAndSettle();
      await tapKey(tester, 'principal_option_group_2');
      await tapKey(tester, 'share_add_submit');
      await tapKey(tester, 'share_add_perms_preset_moderator');
      await tapKey(tester, 'share_add_submit');

      expect(events, [
        'add group_2 read_messages,send_messages,add_reactions,attach_files',
        'add group_2 read_messages,send_messages,add_reactions,attach_files,'
            'mention_everyone,delete_messages,manage_reactions,manage_members',
      ]);
    });

    testWidgets('a locked row gets no picker and no remove', (tester) async {
      await pumpInSheet(tester, channelSheet(lockedKeys: const {'user_1'}));

      expect(key('share_perms_user_1_preset_custom'), findsNothing);
      expect(revokeOf(tester, 'user_1'), isNull);
      expect(revokeOf(tester, 'user_2'), isNotNull);
    });
  });

  group('publish as a website', () {
    Widget websiteSheet({
      String? siteUrl,
      bool canManage = true,
      bool isPublishing = false,
      List<String>? events,
    }) => ShareSheet(
      grants: grants,
      principals: principals,
      canManage: canManage,
      siteUrl: siteUrl,
      isPublishing: isPublishing,
      onSetPublished: (published) => events?.add('publish $published'),
      onCopySite: (url) async => events?.add('copy $url'),
    );

    testWidgets('is left out for a file and for someone who cannot share', (
      tester,
    ) async {
      await pumpInSheet(tester, sheet());
      expect(key('share_publish'), findsNothing);

      await pumpInSheet(tester, websiteSheet(canManage: false));
      expect(key('share_publish'), findsNothing);
    });

    testWidgets('offers to publish, with no address yet', (tester) async {
      final events = <String>[];
      await pumpInSheet(tester, websiteSheet(events: events));

      expect(find.textContaining('without signing in'), findsOneWidget);
      expect(key('share_site_url'), findsNothing);
      await tapKey(tester, 'share_publish');
      expect(events, ['publish true']);
    });

    testBothViewports('shows and copies the address of a published folder', (
      tester,
      size,
    ) async {
      final events = <String>[];
      const url =
          'https://a-quark-with-a-long-name.example.com/sites/family-recipes/';
      await pumpInSheet(
        tester,
        websiteSheet(siteUrl: url, events: events),
        size: size,
      );

      expect(find.text(url), findsOneWidget);
      await tapKey(tester, 'copy_button');
      await tapKey(tester, 'share_publish');
      expect(events, ['copy $url', 'publish false']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ignores taps while a change is in flight', (tester) async {
      final events = <String>[];
      await pumpInSheet(
        tester,
        websiteSheet(isPublishing: true, events: events),
      );
      await tapKey(tester, 'share_publish');
      expect(events, isEmpty);
    });
  });

  group('send a copy', () {
    testWidgets('is left out without onSendCopy', (tester) async {
      await pumpInSheet(tester, sheet());

      expect(key('share_send_copy'), findsNothing);
      expect(find.text('Outside this Quark'), findsNothing);
    });

    testBothViewports('comes first, and reports the button bounds', (
      tester,
      size,
    ) async {
      final origins = <Rect>[];
      await pumpInSheet(
        tester,
        ShareSheet(
          grants: grants,
          principals: principals,
          canManage: true,
          onSendCopy: origins.add,
        ),
        size: size,
      );

      expect(find.text('Outside this Quark'), findsOneWidget);
      expect(key('share_send_copy_help'), findsOneWidget);
      expect(
        tester.getTopLeft(key('share_send_copy')).dy,
        lessThan(tester.getTopLeft(find.text('Who has access')).dy),
      );
      await tapKey(tester, 'share_send_copy');

      expect(origins, [tester.getRect(key('share_send_copy'))]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows even while access loads or failed to load', (
      tester,
    ) async {
      await pumpInSheet(
        tester,
        ShareSheet(
          grants: const [],
          principals: principals,
          isLoading: true,
          onSendCopy: (_) {},
        ),
      );
      expect(key('share_send_copy'), findsOneWidget);

      await pumpInSheet(
        tester,
        ShareSheet(
          grants: const [],
          principals: principals,
          error: 'Only the owner or an admin can change sharing.',
          onSendCopy: (_) {},
        ),
      );
      expect(key('share_send_copy'), findsOneWidget);
    });

    testWidgets('ignores taps and shows progress while sending', (
      tester,
    ) async {
      final origins = <Rect>[];
      await pumpInSheet(
        tester,
        ShareSheet(
          grants: grants,
          principals: principals,
          onSendCopy: origins.add,
          isSendingCopy: true,
        ),
      );

      await tester.tap(key('share_send_copy'));
      await tester.pump();

      expect(origins, isEmpty);
      expect(
        find.descendant(
          of: key('share_send_copy'),
          matching: find.byType(QuarkLoader),
        ),
        findsOneWidget,
      );
    });
  });
}
