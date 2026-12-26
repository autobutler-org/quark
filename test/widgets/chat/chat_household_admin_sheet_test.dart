import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_admin_controller.dart';
import 'package:quark/models/chat_admin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_household_admin_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  ChatAdminOverview buildOverview() => ChatAdminOverview(
    channelCount: 2,
    totalMessages: 40,
    totalStorageBytes: 4096,
    channelsNeedingAttention: 2,
    channels: [
      ChatAdminChannelOverview(
        id: 2,
        name: 'family-budget',
        isDefault: false,
        isPrivate: true,
        anonymous: false,
        createdAt: DateTime(2026, 12, 1),
        memberCount: 3,
        ownerCount: 1,
        messageCount: 30,
        ciphertextBytes: 2048,
        attachmentBytes: 1024,
        totalBytes: 3072,
        latestKeyVersion: 1,
        membersWithLatestKey: 2,
        membersMissingLatestKey: 1,
        waitingForKeyHolder: true,
        needsOwner: false,
      ),
      ChatAdminChannelOverview(
        id: 3,
        name: 'old-trip',
        isDefault: false,
        isPrivate: true,
        anonymous: false,
        createdAt: DateTime(2026, 12, 2),
        memberCount: 2,
        ownerCount: 0,
        messageCount: 10,
        ciphertextBytes: 1024,
        attachmentBytes: 0,
        totalBytes: 1024,
        latestKeyVersion: 1,
        membersWithLatestKey: 2,
        membersMissingLatestKey: 0,
        waitingForKeyHolder: false,
        needsOwner: true,
      ),
    ],
    members: const [
      ChatAdminMemberOverview(
        userId: 10,
        username: 'bob',
        directChannelCount: 2,
      ),
      ChatAdminMemberOverview(
        userId: 11,
        username: 'carol',
        directChannelCount: 1,
      ),
    ],
  );

  testWidgets(
    'transfers channel ownership, displays unverified activity, and handles 409 handover on removal',
    (tester) async {
      final transferred = <(int, int)>[];
      final removed = <(int, int?)>[];
      var channelsRefreshed = 0;

      final controller = ChatAdminController(
        onChannelsChanged: () => channelsRefreshed++,
        getOverview: () async => buildOverview(),
        listEvents: ({before, limit = 50}) async => ChatAdminEventsPage(
          retentionDays: 90,
          events: [
            ChatAdminEvent(
              id: 77,
              channelId: 3,
              channelName: 'old-trip',
              kind: 'member_set',
              actorId: 1,
              actorName: 'admin',
              payload:
                  '{"userId":11,"name":"carol","permissions":["manage_channel"]}',
              verified: false,
              createdAt: DateTime(2026, 12, 26, 9, 0),
            ),
          ],
        ),
        transferOwnership: (channelId, {required userId}) async {
          transferred.add((channelId, userId));
          return ChatAdminTransferOwnershipResult(
            channelId: channelId,
            userId: userId,
          );
        },
        removeUserFromChannels: (userId, {transferOwnershipToUserId}) async {
          if (transferOwnershipToUserId == null) {
            throw const MessageException(
              'transfer channel ownership before removing the sole owner: #family-budget',
            );
          }
          removed.add((userId, transferOwnershipToUserId));
          return const ChatAdminRemoveUserResult(
            removedChannelIds: [2, 3],
            transferredChannelIds: [2],
          );
        },
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChatHouseholdAdminSheet(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Guardrail notice + channel health badges.
      expect(find.text(QuarkChatAdminPanel.guardrailText), findsOneWidget);
      expect(find.text('Waiting for key grant (1)'), findsOneWidget);
      expect(find.text('No owner'), findsOneWidget);

      // Transfer ownership of #old-trip to carol (11).
      await tester.tap(find.byKey(const ValueKey('chat_admin_transfer_3')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chat_transfer_owner_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('carol').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chat_transfer_owner_confirm')),
      );
      await tester.pumpAndSettle();

      expect(transferred, [(3, 11)]);
      expect(channelsRefreshed, 1);

      // Switch to Activity tab and verify Unverified badge renders.
      await tester.tap(find.byKey(const ValueKey('chat_admin_tab_activity')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('chat_admin_unverified_77')),
        findsOneWidget,
      );

      // Switch to Members tab and remove bob (10): first without handover (409),
      // then choosing carol (11) as handover target.
      await tester.tap(find.byKey(const ValueKey('chat_admin_tab_members')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chat_admin_remove_member_10')),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('chat_remove_member_confirm')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('chat_remove_member_error')),
        findsOneWidget,
      );
      expect(find.textContaining('#family-budget'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('chat_remove_handover_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('carol').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chat_remove_member_confirm')),
      );
      await tester.pumpAndSettle();

      expect(removed, [(10, 11)]);
      expect(channelsRefreshed, 2);
      expect(tester.takeException(), isNull);
    },
  );
}
