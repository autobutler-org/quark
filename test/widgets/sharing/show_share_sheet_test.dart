import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/chat_channel_share_target.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/controllers/send_copy_controller.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/browser_sending.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/sharing/show_share_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:share_plus/share_plus.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/text_scale.dart';

/// The share sheet host (#1911). Removing or demoting an owner can leave an
/// item that only admins manage, so it asks first, and sends nothing until
/// the admin confirms.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final requests = <http.Request>[];
  late int loadStatus;
  late int siteStatus;
  late bool noneShared;
  late List<Map<String, Object?>> shareLinks;

  const bobOwner = {
    'userId': 2,
    'name': 'bob',
    'builtin': false,
    'level': 'owner',
    'from': 'Family',
  };
  const everyoneFromTop = {
    'groupId': 1,
    'name': 'everyone',
    'builtin': true,
    'level': 'read',
    'from': '',
  };

  Map<String, Object> access(List<Object> grants) => {
    'deviceSerial': 'ssd1',
    'relPath': 'Family',
    'canManage': true,
    'canGrantOwner': true,
    'grants': grants,
  };

  setUp(() {
    requests.clear();
    loadStatus = 200;
    siteStatus = 200;
    noneShared = false;
    shareLinks = [];
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request);
      if (request.url.path == '$apiBasePath/sites') {
        final path = request.method == 'PUT' ? '/sites/family/' : '';
        return http.Response(
          jsonEncode(siteStatus == 200 ? {'path': path} : {'error': 'no'}),
          siteStatus,
        );
      }
      if (request.url.path == '$apiBasePath/shares') {
        if (request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final secs = (body['expiresInSeconds'] as num?)?.toInt() ?? 604800;
          final created = <String, Object?>{
            'id': shareLinks.length + 1,
            'path': '/s/tok${shareLinks.length + 1}',
            'deviceSerial': body['deviceSerial'] ?? '',
            'relPath': body['relPath'] ?? '',
            'name': 'Family',
            'isDir': true,
            'hasPassword': (body['password'] as String? ?? '').isNotEmpty,
            'expiresAt': secs == 0
                ? null
                : DateTime.now()
                      .toUtc()
                      .add(Duration(seconds: secs))
                      .toIso8601String(),
            'expired': false,
            'createdAt': DateTime.now().toUtc().toIso8601String(),
            'lastAccessedAt': null,
            'accessCount': 0,
            'createdBy': 1,
            'createdByUsername': 'ada',
          };
          shareLinks.insert(0, created);
          return http.Response(jsonEncode(created), 201);
        }
        return http.Response(jsonEncode({'items': shareLinks}), 200);
      }
      if (request.url.path.startsWith('$apiBasePath/shares/')) {
        final id = int.parse(request.url.pathSegments.last);
        if (request.method == 'PATCH') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final secs = (body['expiresInSeconds'] as num).toInt();
          final idx = shareLinks.indexWhere((l) => l['id'] == id);
          if (idx >= 0) {
            shareLinks[idx] = {
              ...shareLinks[idx],
              'expiresAt': secs == 0
                  ? null
                  : DateTime.now()
                        .toUtc()
                        .add(Duration(seconds: secs))
                        .toIso8601String(),
              'expired': false,
            };
            return http.Response(jsonEncode(shareLinks[idx]), 200);
          }
          return http.Response(jsonEncode({'error': 'not found'}), 404);
        }
        if (request.method == 'DELETE') {
          shareLinks.removeWhere((l) => l['id'] == id);
          return http.Response('', 204);
        }
      }
      if (request.url.path == '$apiBasePath/access/principals') {
        return http.Response(
          jsonEncode({
            'users': [
              {'id': 2, 'username': 'bob'},
            ],
            'groups': [
              {'id': 1, 'name': 'everyone', 'builtin': true},
            ],
          }),
          200,
        );
      }
      if (request.method == 'GET' && loadStatus != 200) {
        return http.Response(
          jsonEncode({
            'error': 'only the owner or an admin can change sharing',
          }),
          loadStatus,
        );
      }
      final grants = switch (request.method) {
        'DELETE' => [everyoneFromTop],
        'PUT' => [
          {...bobOwner, 'level': 'write'},
          everyoneFromTop,
        ],
        _ => [if (!noneShared) bobOwner, if (!noneShared) everyoneFromTop],
      };
      return http.Response(jsonEncode(access(grants)), 200);
    });
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  Future<void> openSheet(
    WidgetTester tester, {
    bool setView = true,
    String relPath = 'Family',
    bool isFolder = false,
    bool manage = true,
  }) async {
    if (setView) {
      setViewport(tester, const Size(1280, 800));
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showShareSheet(
                context,
                deviceSerial: 'ssd1',
                relPath: relPath,
                name: 'Family',
                isFolder: isFolder,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final manageRow = find.byKey(const ValueKey('share_manage'));
    if (manage && manageRow.evaluate().isNotEmpty) {
      await tester.tap(manageRow);
      await tester.pumpAndSettle();
    }
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  Iterable<http.Request> changes() =>
      requests.where((r) => r.method == 'PUT' || r.method == 'DELETE');

  testWidgets('publishes a folder and takes it down again', (tester) async {
    await openSheet(tester, isFolder: true);
    expect(find.byKey(const ValueKey('share_site_url')), findsNothing);

    await tapKey(tester, 'share_publish');
    expect(jsonDecode(changes().last.body), {
      'deviceSerial': 'ssd1',
      'relPath': 'Family',
    });
    expect(find.textContaining('/sites/family/'), findsOneWidget);

    await tapKey(tester, 'share_publish');
    expect(changes().map((r) => r.method), ['PUT', 'DELETE']);
    expect(find.byKey(const ValueKey('share_site_url')), findsNothing);
  });

  testWidgets('offers no website for a file', (tester) async {
    await openSheet(tester);
    expect(find.byKey(const ValueKey('share_publish')), findsNothing);
    expect(requests.where((r) => r.url.path == '$apiBasePath/sites'), isEmpty);
  });

  testWidgets('a Quark that cannot say leaves the website out', (tester) async {
    siteStatus = 404;
    await openSheet(tester, isFolder: true);
    expect(find.byKey(const ValueKey('share_publish')), findsNothing);
    expect(find.text('Who has access'), findsOneWidget);
  });

  testWidgets('a refused publish says why and stays off', (tester) async {
    await openSheet(tester, isFolder: true);
    siteStatus = 400;
    await tapKey(tester, 'share_publish');
    expect(find.byKey(const ValueKey('share_site_url')), findsNothing);
    expect(
      tester
          .widget<SettingsRow>(find.byKey(const ValueKey('share_publish')))
          .value,
      isFalse,
    );
  });

  testWidgets('opens on faces, with the full controls folded away', (
    tester,
  ) async {
    await openSheet(tester, manage: false);
    expect(find.byKey(const ValueKey('quick_share_user_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick_share_group_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('principal_search')), findsNothing);
    expect(find.text('Share link'), findsNothing);

    // Tapping an already-shared face expands Manage access, and tapping again
    // keeps it open while the explicit Manage access row still toggles (#6040).
    await tapKey(tester, 'quick_share_user_2');
    expect(find.byKey(const ValueKey('principal_search')), findsOneWidget);

    await tapKey(tester, 'quick_share_user_2');
    expect(find.byKey(const ValueKey('principal_search')), findsOneWidget);

    await tapKey(tester, 'share_manage');
    expect(find.byKey(const ValueKey('principal_search')), findsNothing);
  });

  testWidgets('one tap on a face shares, and Undo takes it back', (
    tester,
  ) async {
    noneShared = true;
    await openSheet(tester, manage: false);
    expect(find.bySemanticsLabel('Share with bob'), findsOneWidget);

    await tapKey(tester, 'quick_share_user_2');
    expect(jsonDecode(changes().single.body)['level'], 'read');
    expect(find.text('bob can view this'), findsOneWidget);

    await tapKey(tester, 'share_undo');
    expect(changes().last.method, 'DELETE');
    expect(find.text('bob can view this'), findsNothing);
  });

  testWidgets('loads who has access to the item', (tester) async {
    await openSheet(tester);

    final load = requests.firstWhere(
      (r) => r.url.path == '$apiBasePath/access',
    );
    expect(load.url.queryParameters, {'serial': 'ssd1', 'relPath': 'Family'});
    expect(find.text('Share Family'), findsOneWidget);
    expect(find.byKey(const ValueKey('share_grant_user_2')), findsOneWidget);
    expect(find.text('Can view · From /'), findsOneWidget);
  });

  testWidgets('asks before removing an owner, and removes only on confirm', (
    tester,
  ) async {
    await openSheet(tester);

    await tapKey(tester, 'share_revoke_user_2');
    expect(find.text("Remove bob's access?"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('revoke_owner_cancel')));
    await tester.pumpAndSettle();
    expect(changes(), isEmpty);

    await tapKey(tester, 'share_revoke_user_2');
    await tester.tap(find.byKey(const ValueKey('revoke_owner_confirm')));
    await tester.pumpAndSettle();

    expect(jsonDecode(changes().single.body), {
      'deviceSerial': 'ssd1',
      'relPath': 'Family',
      'userId': 2,
    });
    expect(
      find.byKey(const ValueKey('share_grant_user_2')),
      findsNothing,
      reason: "the Quark's answer replaced the list",
    );
  });

  testWidgets('asks before giving an owner a lower level', (tester) async {
    await openSheet(tester);

    await tapKey(tester, 'share_level_user_2');
    await tester.tap(find.byKey(const ValueKey('share_level_user_2_write')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('demote_owner_confirm')), findsOneWidget);
    expect(changes(), isEmpty);

    await tester.tap(find.byKey(const ValueKey('demote_owner_confirm')));
    await tester.pumpAndSettle();

    expect(changes().single.method, 'PUT');
    expect(jsonDecode(changes().single.body)['level'], 'write');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('share_grant_user_2')),
        matching: find.text('Can edit'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('asks before the share form gives an owner a lower level', (
    tester,
  ) async {
    await openSheet(tester);

    Future<void> shareBobAsEditor() async {
      await tester.enterText(
        find.byKey(const ValueKey('principal_search')),
        'bob',
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'principal_option_user_2');
      await tapKey(tester, 'share_add_level_write');
      await tapKey(tester, 'share_add_submit');
    }

    await shareBobAsEditor();
    expect(find.text('Stop bob being an owner?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('demote_owner_cancel')));
    await tester.pumpAndSettle();
    expect(changes(), isEmpty);

    await shareBobAsEditor();
    await tester.tap(find.byKey(const ValueKey('demote_owner_confirm')));
    await tester.pumpAndSettle();

    expect(changes().single.method, 'PUT');
    expect(jsonDecode(changes().single.body)['level'], 'write');
  });

  testWidgets('a reader can still send the file', (tester) async {
    loadStatus = 403;
    await openSheet(tester);

    expect(find.byKey(const ValueKey('share_send_copy')), findsOneWidget);
    expect(find.textContaining('Only the owner'), findsNothing);
    expect(find.byKey(const ValueKey('share_manage')), findsNothing);
  });

  group('for a chat channel (#2422)', () {
    const member = {
      ChatPermission.readMessages,
      ChatPermission.sendMessages,
      ChatPermission.addReactions,
      ChatPermission.attachFiles,
    };
    const everyoneRow = ChatMember(
      groupId: 1,
      name: 'everyone',
      permissions: member,
      builtin: true,
    );
    final owner = ChatPermission.values.toSet();
    late List<String> calls;
    late List<ChatMember> members;

    String ids(Set<ChatPermission>? permissions) => permissions == null
        ? 'none'
        : [
            for (final p in ChatPermission.values)
              if (permissions.contains(p)) p.id,
          ].join(',');

    Future<void> openChannel(
      WidgetTester tester,
      ChatChannel channel, {
      Size size = const Size(1280, 800),
    }) async {
      calls = [];
      setViewport(tester, size);
      final target = ChatChannelShareTarget(
        channel: channel,
        selfUserId: 7,
        listMembers: (_) async => members,
        setMember: (id, {userId, groupId, required permissions}) async {
          calls.add('set $id user=$userId ${ids(permissions)}');
          members = [
            for (final m in members)
              if (m.userId != userId || userId == null) m,
            ChatMember(userId: userId, name: 'bob', permissions: permissions),
          ];
          return (members: members, event: null);
        },
        removeMember: (id, {userId, groupId}) async {
          calls.add('remove $id user=$userId group=$groupId');
          members = [
            for (final m in members)
              if (m.groupId != groupId || m.userId != userId) m,
          ];
          return (members: members, event: null);
        },
        signMemberChange: (event, {userId, groupId, permissions}) async =>
            calls.add('sign user=$userId group=$groupId ${ids(permissions)}'),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showShareSheetFor(
                  context,
                  target: target,
                  name: '#${channel.name}',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('adds a Moderator and removes a group', (tester) async {
      members = const [everyoneRow];
      await openChannel(
        tester,
        ChatChannel(id: 2, name: 'design', permissions: owner),
      );
      expect(find.text('Share #design'), findsOneWidget);
      expect(
        requests.where((r) => r.url.path == '$apiBasePath/access'),
        isEmpty,
      );

      await tester.enterText(
        find.byKey(const ValueKey('principal_search')),
        'bob',
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'principal_option_user_2');
      await tapKey(tester, 'share_add_perms_preset_moderator');
      await tapKey(tester, 'share_add_submit');
      expect(find.byKey(const ValueKey('share_grant_user_2')), findsOneWidget);

      // everyone reads, so removing it warns that the key rotates.
      await tapKey(tester, 'share_revoke_group_1');
      expect(find.textContaining("key will change"), findsOneWidget);
      await tapKey(tester, 'rotate_key_confirm');
      expect(calls, [
        'set 2 user=2 read_messages,send_messages,add_reactions,attach_files,'
            'mention_everyone,delete_messages,manage_reactions,manage_members',
        'sign user=2 group=null read_messages,send_messages,add_reactions,attach_files,'
            'mention_everyone,delete_messages,manage_reactions,manage_members',
        'remove 2 user=null group=1',
        'sign user=null group=1 none',
      ]);
      expect(find.byKey(const ValueKey('share_grant_group_1')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // #2585: a channel with many members made the sheet taller than a phone,
    // leaving no scrim to tap and no close button, so it could not be closed.
    for (final (label, size) in [
      ('narrow', const Size(360, 640)),
      ('wide', const Size(1280, 800)),
    ]) {
      final many = [
        for (var i = 10; i < 40; i++)
          ChatMember(userId: i, name: 'member$i', permissions: member),
      ];

      testWidgets('a tall member list still closes by its button ($label)', (
        tester,
      ) async {
        members = many;
        await openChannel(
          tester,
          ChatChannel(id: 2, name: 'design', permissions: owner),
          size: size,
        );
        final sheet = tester.getRect(find.byType(BottomSheet));
        expect(sheet.height, lessThanOrEqualTo(size.height * 0.85));

        await tester.tap(find.byKey(const ValueKey('quark_sheet_close')));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
      });
    }

    testWidgets('a custom set shows as Custom', (tester) async {
      members = const [
        ChatMember(
          userId: 2,
          name: 'bob',
          permissions: {ChatPermission.manageMembers},
        ),
      ];
      await openChannel(
        tester,
        ChatChannel(id: 2, name: 'design', permissions: owner),
      );

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('share_grant_user_2')),
          matching: find.text('Custom'),
        ),
        findsWidgets,
      );
    });

    testWidgets('dropping read_messages warns first', (tester) async {
      members = const [ChatMember(userId: 2, name: 'bob', permissions: member)];
      await openChannel(
        tester,
        ChatChannel(id: 2, name: 'design', permissions: owner),
      );

      await tapKey(tester, 'share_perms_user_2_preset_custom');
      await tapKey(tester, 'share_perms_user_2_read_messages');
      // bob keeps nothing but would lose the key: clearing the last box
      // offers removal, with the rotation warning.
      expect(find.textContaining("key will change"), findsOneWidget);
      await tapKey(tester, 'rotate_key_cancel');
      expect(calls, isEmpty);

      // Adding a bit takes nothing away.
      await tapKey(tester, 'share_perms_user_2_manage_members');
      expect(find.textContaining("key will change"), findsNothing);
      expect(
        calls.first,
        'set 2 user=2 read_messages,send_messages,add_reactions,'
        'attach_files,manage_members',
      );

      // Keeping manage_members without read_messages warns first.
      await tapKey(tester, 'share_perms_user_2_read_messages');
      expect(find.textContaining("key will change"), findsOneWidget);
      await tapKey(tester, 'rotate_key_confirm');
      expect(calls[2], 'set 2 user=2 manage_members');
    });

    testWidgets('a manage-only set changes without a key warning', (
      tester,
    ) async {
      // A manage-only set holds no key; another manage-only set takes
      // nothing away and asks nothing.
      members = const [
        ChatMember(
          userId: 2,
          name: 'bob',
          permissions: {ChatPermission.manageMembers},
        ),
      ];
      await openChannel(
        tester,
        ChatChannel(id: 2, name: 'design', permissions: owner),
      );
      await tapKey(tester, 'share_perms_user_2_manage_channel');
      expect(find.textContaining("key will change"), findsNothing);
      expect(calls, [
        'set 2 user=2 manage_channel,manage_members',
        'sign user=2 group=null manage_channel,manage_members',
      ]);
    });

    testWidgets('clearing every box removes the member', (tester) async {
      members = const [
        ChatMember(
          userId: 2,
          name: 'bob',
          permissions: {ChatPermission.manageMembers},
        ),
      ];
      await openChannel(
        tester,
        ChatChannel(id: 2, name: 'design', permissions: owner),
      );

      await tapKey(tester, 'share_perms_user_2_manage_members');
      expect(calls, [
        'remove 2 user=2 group=null',
        'sign user=2 group=null none',
      ]);
    });

    testWidgets('permissions the caller lacks are disabled', (tester) async {
      members = const [everyoneRow];
      await openChannel(
        tester,
        const ChatChannel(
          id: 2,
          name: 'design',
          permissions: {
            ChatPermission.readMessages,
            ChatPermission.sendMessages,
            ChatPermission.addReactions,
            ChatPermission.deleteMessages,
            ChatPermission.manageMembers,
          },
        ),
      );

      await tapKey(tester, 'share_add_perms_preset_custom');
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('share_add_perms_manage_channel')),
            )
            .onChanged,
        isNull,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('share_add_perms_preset_owner')),
            )
            .onSelected,
        isNull,
      );
    });

    testWidgets("keeps general's everyone row", (tester) async {
      members = const [everyoneRow];
      await openChannel(
        tester,
        ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: owner,
        ),
      );

      expect(find.byKey(const ValueKey('share_grant_group_1')), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('share_revoke_group_1')),
            )
            .onPressed,
        isNull,
        reason: 'shown, but it cannot be removed',
      );
    });
  });

  // #2606, #2603, #2605: the sheet survives 200% text on a phone and a
  // desktop, top to bottom and with a level menu open, and every control in
  // it is labeled and big enough to hit.
  testLargeText('the sheet lays out', (tester, size) async {
    await openSheet(tester, setView: false);

    expect(tester.takeException(), isNull);
    // A phone at this size opens the sheet scrolled, and a row cut off by its
    // edge reads as a small target; the wide case checks the same rows whole.
    if (size == wideViewport) await expectTapTargetGuidelines(tester);

    await tester.ensureVisible(find.byKey(const ValueKey('share_add_submit')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tapKey(tester, 'share_level_user_2');
    expect(tester.takeException(), isNull);
  });

  group('send a copy', () {
    late List<String> downloads;
    late List<ShareParams> shared;

    void fakeSend({
      bool locationKept = false,
      bool pdfShowsAll = true,
      Object? failure,
    }) {
      downloads = [];
      shared = [];
      pdfToSendShowsAll = (path, {serial}) async => pdfShowsAll;
      downloadCopyToSend =
          (
            path, {
            serial,
            required fileName,
            format,
            abortTrigger,
            onProgress,
          }) async {
            if (failure != null) throw failure;
            downloads.add('$serial:$path:$fileName');
            return SendableCopy(
              path: '/tmp/x/$fileName',
              locationKept: locationKept,
            );
          };
      shareThroughSystem = (params) async {
        shared.add(params);
        return const ShareResult('', ShareResultStatus.success);
      };
      addTearDown(() {
        pdfToSendShowsAll = FilesService.pdfShowsAll;
        downloadCopyToSend = FilesService.downloadForSending;
        shareThroughSystem = SharePlus.instance.share;
      });
    }

    testWidgets('saves the file in a browser with no share menu', (
      tester,
    ) async {
      fakeSend();
      browserSending = _Browser()..canShareFiles = false;
      final saved = <String?>[];
      saveCopyToSend = (path, {serial, required fileName, format}) async {
        saved.add(fileName);
        return (savedAt: 'x', locationKept: false);
      };
      addTearDown(() {
        browserSending = null;
        saveCopyToSend = FilesService.saveCopy;
      });
      await openSheet(tester, relPath: 'talks/Family.qslide');
      expect(find.text('Save a copy to send'), findsOneWidget);
      await tapKey(tester, 'share_send_copy');
      expect(saved, ['Family.pptx']);
      expect(shared, isEmpty);
      expect(find.textContaining('Saved to this device.'), findsOneWidget);
    });

    testWidgets('copies the file on Linux', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      fakeSend();
      final calls = <Object?>[];
      const channel = MethodChannel('org.autobutler.quark/clipboard');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add((call.method, call.arguments));
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await openSheet(tester, relPath: 'talks/Family.qslide');
      await tester.tap(find.text('Copy it to send'));
      await tester.pumpAndSettle();
      expect(calls.single, isA<(String, Object?)>());
      final (method, paths) = calls.single! as (String, Object?);
      expect(method, 'copyFiles');
      expect(paths, ['/tmp/x/Family.pptx']);
      expect(shared, isEmpty);
      expect(find.textContaining('Copied.'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    group('several', () {
      Future<void> openSeveral(WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showSendSheet(
                    context,
                    title: 'Send 2 photos',
                    files: const [
                      (deviceSerial: '', relPath: 'a/1.jpg', isFolder: false),
                      (deviceSerial: 's', relPath: 'b/2.jpg', isFolder: false),
                    ],
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
      }

      testWidgets('go straight to the share menu, and the sheet closes', (
        tester,
      ) async {
        fakeSend();
        await openSeveral(tester);
        expect(downloads, ['null:a/1.jpg:1.jpg', 's:b/2.jpg:2.jpg']);
        expect(shared.single.files, hasLength(2));
        expect(shared.single.sharePositionOrigin, isNotNull);
        expect(find.text('Send 2 photos'), findsNothing);
      });

      testWidgets('a failure stays to be read and tried again', (tester) async {
        fakeSend(failure: Exception('gone'));
        await openSeveral(tester);
        expect(
          find.text(Errors.message(Exception('gone'), 'send them')),
          findsOneWidget,
        );
        fakeSend();
        await tapKey(tester, 'share_send_copy');
        expect(shared, hasLength(1));
        expect(find.text('Send 2 photos'), findsNothing);
      });
    });

    testWidgets('a browser that wants another tap says so', (tester) async {
      fakeSend();
      final browser = _Browser();
      browserSending = browser;
      addTearDown(() => browserSending = null);
      await openSheet(tester);
      await tapKey(tester, 'share_send_copy');
      expect(shared, isEmpty);
      expect(find.text('Choose an app'), findsOneWidget);
      browser.tapIsFresh = true;
      await tapKey(tester, 'share_send_copy');
      expect(shared, hasLength(1));
      expect(find.text('Send with another app'), findsOneWidget);
    });

    testWidgets('a file goes out under its own name, not the title', (
      tester,
    ) async {
      fakeSend();
      await openSheet(tester, relPath: 'talks/Family.qslide');

      await tapKey(tester, 'share_send_copy');

      expect(downloads, ['ssd1:talks/Family.qslide:Family.pptx']);
    });

    testWidgets('a chip says and changes what a document goes out as', (
      tester,
    ) async {
      fakeSend();
      await openSheet(tester, relPath: 'notes/Family.qdoc');
      expect(find.text('As PDF'), findsOneWidget);

      await tapKey(tester, 'share_send_format');
      expect(find.textContaining('qdoc'), findsNothing);
      await tapKey(tester, 'share_send_format_option_quark');
      expect(find.text('As Quark file'), findsOneWidget);
      await tapKey(tester, 'share_send_copy');

      expect(downloads, ['ssd1:notes/Family.qdoc:Family.qdoc']);
    });

    testWidgets('a document a PDF cannot show goes out as Word, saying why', (
      tester,
    ) async {
      fakeSend(pdfShowsAll: false);
      await openSheet(tester, relPath: 'notes/Family.qdoc');
      expect(find.text('As Word'), findsOneWidget);
      expect(
        find.text('A PDF can’t show some of its characters.'),
        findsOneWidget,
      );

      await tapKey(tester, 'share_send_format');
      await tapKey(tester, 'share_send_format_option_pdf');
      expect(
        find.text('Some characters won’t show in the PDF.'),
        findsOneWidget,
      );
    });

    testWidgets('an ordinary file has nothing to choose', (tester) async {
      fakeSend();
      await openSheet(tester, relPath: 'Family.pdf');
      expect(find.byKey(const ValueKey('share_send_format')), findsNothing);
    });

    testWidgets('a folder goes out as a zip', (tester) async {
      fakeSend();
      await openSheet(tester, relPath: 'trips/Family/', isFolder: true);

      await tapKey(tester, 'share_send_copy');

      expect(downloads, ['ssd1:trips/Family/:Family.zip']);
      expect(shared.single.files!.single.path, '/tmp/x/Family.zip');
    });

    testWidgets('sends the item through the system share menu', (tester) async {
      fakeSend();
      await openSheet(tester);

      await tapKey(tester, 'share_send_copy');

      expect(downloads, ['ssd1:Family:Family']);
      expect(shared.single.files!.single.path, '/tmp/x/Family');
      expect(shared.single.sharePositionOrigin, isNotNull);
      expect(changes(), isEmpty);
    });

    testWidgets('asks before sending a location it could not remove', (
      tester,
    ) async {
      fakeSend(locationKept: true);
      await openSheet(tester);

      // The button keeps spinning under the question, so nothing settles.
      Future<void> pumpDialog() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      await tester.ensureVisible(find.byKey(const ValueKey('share_send_copy')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('share_send_copy')));
      await pumpDialog();
      expect(find.text('Send Family with its location?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('send_copy_location_cancel')));
      await tester.pumpAndSettle();
      expect(shared, isEmpty);

      await tester.tap(find.byKey(const ValueKey('share_send_copy')));
      await pumpDialog();
      await tester.tap(
        find.byKey(const ValueKey('send_copy_location_confirm')),
      );
      await tester.pumpAndSettle();
      expect(shared, hasLength(1));
    });

    testWidgets('a video says it may hold a location, and just goes', (
      tester,
    ) async {
      fakeSend(locationKept: true);
      await openSheet(tester, relPath: 'Beach.mov', manage: false);
      expect(find.text('May include where it was taken'), findsOneWidget);

      await tapKey(tester, 'share_send_copy');
      expect(shared, hasLength(1));
    });

    testWidgets('a file is ready before it is asked for, a folder is not', (
      tester,
    ) async {
      fakeSend();
      await openSheet(tester, relPath: 'a.pdf');
      expect(downloads, ['ssd1:a.pdf:a.pdf']);
      await tapKey(tester, 'share_send_copy');
      expect(downloads, hasLength(1));
      expect(shared, hasLength(1));
    });

    testWidgets('a folder waits to be asked for', (tester) async {
      fakeSend();
      await openSheet(tester, relPath: 'trips/Family', isFolder: true);
      expect(downloads, isEmpty);
    });

    testWidgets('a big file shows how far along it is, and can be canceled', (
      tester,
    ) async {
      fakeSend();
      late void Function(int, int?) report;
      downloadCopyToSend =
          (
            path, {
            serial,
            required fileName,
            format,
            abortTrigger,
            onProgress,
          }) async {
            report = onProgress!;
            onProgress(0, 1 << 30);
            await abortTrigger;
            throw Exception('aborted');
          };
      await openSheet(tester, relPath: 'Beach.mov', manage: false);
      await tester.tap(find.byKey(const ValueKey('share_send_copy')));
      await tester.pump();
      report(1 << 29, 1 << 30);
      await tester.pump();
      expect(find.textContaining('50%'), findsOneWidget);

      await tapKey(tester, 'share_send_cancel');
      expect(find.text('Send with another app'), findsOneWidget);
      expect(find.textContaining("Couldn't"), findsNothing);
      expect(shared, isEmpty);
    });

    testWidgets('a failure shows in the sheet', (tester) async {
      final failure = Exception('offline');
      fakeSend(failure: failure);
      await openSheet(tester);

      await tapKey(tester, 'share_send_copy');

      expect(find.text(Errors.message(failure, 'send it')), findsOneWidget);
      expect(shared, isEmpty);
    });
  });

  group('share links', () {
    testWidgets('creates with default 7-day expiry, extends, and revokes', (
      tester,
    ) async {
      await openSheet(tester);

      await tapKey(tester, 'share_link_create');
      final postReq = requests.firstWhere(
        (r) => r.method == 'POST' && r.url.path == '$apiBasePath/shares',
      );
      expect(jsonDecode(postReq.body), {
        'deviceSerial': 'ssd1',
        'relPath': 'Family',
        'expiresInSeconds': 604800,
      });
      expect(find.textContaining('/s/tok1'), findsOneWidget);
      expect(find.text('Expires in 7 days'), findsOneWidget);

      await tapKey(tester, 'share_link_extend_1');
      await tapKey(tester, 'share_link_extend_1_never');
      final patchReq = requests.firstWhere(
        (r) => r.method == 'PATCH' && r.url.path == '$apiBasePath/shares/1',
      );
      expect(jsonDecode(patchReq.body), {'expiresInSeconds': 0});
      expect(find.text('Never expires'), findsOneWidget);

      await tapKey(tester, 'share_link_revoke_1');
      expect(find.text('Remove this share link?'), findsOneWidget);
      await tapKey(tester, 'revoke_share_link_confirm');
      expect(
        requests.any(
          (r) => r.method == 'DELETE' && r.url.path == '$apiBasePath/shares/1',
        ),
        isTrue,
      );
      expect(find.byKey(const ValueKey('share_link_row_1')), findsNothing);
    });
  });
}

class _Browser implements BrowserSending {
  @override
  bool canShareFiles = true;
  @override
  bool tapIsFresh = false;

  @override
  Future<void> save(String url, String name) async {}
}
