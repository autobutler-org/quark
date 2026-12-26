import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_admin_controller.dart';
import 'package:quark/models/chat_admin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  final fixedNow = DateTime(2026, 12, 26, 14, 30);

  ChatAdminOverview sampleOverview({bool orphaned = true}) => ChatAdminOverview(
    channelCount: 2,
    totalMessages: 25,
    totalStorageBytes: 2048,
    channelsNeedingAttention: orphaned ? 1 : 0,
    channels: [
      ChatAdminChannelOverview(
        id: 1,
        name: 'general',
        isDefault: true,
        isPrivate: false,
        anonymous: false,
        createdAt: DateTime(2026, 12, 1),
        memberCount: 3,
        ownerCount: 0,
        messageCount: 20,
        ciphertextBytes: 1024,
        attachmentBytes: 0,
        totalBytes: 1024,
        latestKeyVersion: 1,
        membersWithLatestKey: 3,
        membersMissingLatestKey: 0,
        waitingForKeyHolder: false,
        needsOwner: false,
      ),
      ChatAdminChannelOverview(
        id: 2,
        name: 'old-trip',
        isDefault: false,
        isPrivate: true,
        anonymous: false,
        createdAt: DateTime(2026, 12, 2),
        memberCount: 2,
        ownerCount: orphaned ? 0 : 1,
        messageCount: 5,
        ciphertextBytes: 512,
        attachmentBytes: 512,
        totalBytes: 1024,
        latestKeyVersion: 1,
        membersWithLatestKey: 2,
        membersMissingLatestKey: 0,
        waitingForKeyHolder: false,
        needsOwner: orphaned,
      ),
    ],
    members: const [
      ChatAdminMemberOverview(
        userId: 10,
        username: 'bob',
        directChannelCount: 1,
      ),
      ChatAdminMemberOverview(
        userId: 11,
        username: 'carol',
        directChannelCount: 1,
      ),
    ],
  );

  test(
    'loads overview and events, maps view items, and pages older events',
    () async {
      final beforeCalls = <int?>[];
      final controller = ChatAdminController(
        now: () => fixedNow,
        getOverview: () async => sampleOverview(),
        listEvents: ({before, limit = 50}) async {
          beforeCalls.add(before);
          if (before == null) {
            return ChatAdminEventsPage(
              retentionDays: 90,
              nextBefore: 50,
              events: [
                ChatAdminEvent(
                  id: 51,
                  channelId: 2,
                  channelName: 'old-trip',
                  kind: 'member_set',
                  actorId: null,
                  actorName: '',
                  payload:
                      '{"name":"Anonymous 1001","permissions":["read_messages"]}',
                  verified: false,
                  createdAt: DateTime(2026, 12, 26, 10, 5),
                ),
                ChatAdminEvent(
                  id: 50,
                  channelId: 1,
                  channelName: 'general',
                  kind: 'key_created',
                  actorId: 10,
                  actorName: 'bob',
                  payload: '{"version":1}',
                  verified: true,
                  createdAt: DateTime(2026, 12, 25, 9, 0),
                ),
              ],
            );
          }
          return ChatAdminEventsPage(
            retentionDays: 90,
            events: [
              ChatAdminEvent(
                id: 49,
                channelId: 2,
                channelName: 'old-trip',
                kind: 'retention_set',
                actorId: 11,
                actorName: 'carol',
                payload: '{"days":30}',
                verified: true,
                createdAt: DateTime(2026, 12, 20, 8, 0),
              ),
            ],
          );
        },
      );
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.summaryData.channelCount, 2);
      expect(controller.summaryData.totalMessages, 25);
      expect(controller.summaryData.channelsNeedingAttention, 1);
      expect(controller.channelItems.length, 2);
      expect(controller.channelItems[1].needsOwner, isTrue);
      expect(controller.activityItems.length, 2);
      expect(
        controller.activityItems[0].summary,
        'Set Anonymous 1001 to Viewer',
      );
      expect(controller.activityItems[0].verified, isFalse);
      expect(controller.activityItems[1].summary, 'bob created key v1');
      expect(controller.activityItems[1].verified, isTrue);
      expect(controller.hasMoreActivity, isTrue);

      controller.selectTab(ChatAdminTab.activity);
      expect(controller.selectedTab, ChatAdminTab.activity);

      await controller.loadMoreEvents();
      expect(beforeCalls, [null, 50]);
      expect(controller.activityItems.length, 3);
      expect(
        controller.activityItems[2].summary,
        'carol set auto-delete to 30 days',
      );
      expect(controller.hasMoreActivity, isFalse);
    },
  );

  test(
    'transferOwnership and removeUserFromChannels refresh and notify',
    () async {
      var orphaned = true;
      var channelsChangedCalls = 0;
      final transfers = <(int, int)>[];
      final removals = <(int, int?)>[];

      final controller = ChatAdminController(
        now: () => fixedNow,
        onChannelsChanged: () => channelsChangedCalls++,
        getOverview: () async => sampleOverview(orphaned: orphaned),
        listEvents: ({before, limit = 50}) async =>
            const ChatAdminEventsPage(events: [], retentionDays: 90),
        transferOwnership: (channelId, {required userId}) async {
          transfers.add((channelId, userId));
          orphaned = false;
          return ChatAdminTransferOwnershipResult(
            channelId: channelId,
            userId: userId,
          );
        },
        removeUserFromChannels: (userId, {transferOwnershipToUserId}) async {
          if (transferOwnershipToUserId == null) {
            throw const MessageException(
              'transfer channel ownership before removing the sole owner: #old-trip',
            );
          }
          removals.add((userId, transferOwnershipToUserId));
          return const ChatAdminRemoveUserResult(
            removedChannelIds: [2],
            transferredChannelIds: [2],
          );
        },
      );
      addTearDown(controller.dispose);

      await controller.load();
      final transferred = await controller.transferOwnership(2, userId: 11);
      expect(transferred, isTrue);
      expect(transfers, [(2, 11)]);
      expect(channelsChangedCalls, 1);
      expect(controller.summaryData.channelsNeedingAttention, 0);

      final failedRemoval = await controller.removeUserFromChannels(10);
      expect(failedRemoval, isFalse);
      expect(controller.actionError, isA<MessageException>());
      expect(channelsChangedCalls, 1);

      controller.clearActionError();
      expect(controller.actionError, isNull);

      final succeededRemoval = await controller.removeUserFromChannels(
        10,
        transferOwnershipToUserId: 11,
      );
      expect(succeededRemoval, isTrue);
      expect(removals, [(10, 11)]);
      expect(channelsChangedCalls, 2);
    },
  );

  test('records loadError when initial fetch fails', () async {
    final controller = ChatAdminController(
      getOverview: () async => throw ApiException(500, 'overview failed'),
      listEvents: ({before, limit = 50}) async =>
          const ChatAdminEventsPage(events: [], retentionDays: 90),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.loadError, isA<ApiException>());
  });
}
