import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const sampleSummary = ChatAdminSummaryData(
    channelCount: 3,
    totalMessages: 142,
    formattedStorage: '18.4 MB',
    channelsNeedingAttention: 2,
    retentionDays: 90,
  );

  const sampleChannels = [
    ChatAdminChannelHealthItem(
      id: '1',
      name: 'general',
      isDefault: true,
      memberCount: 4,
      messageCount: 96,
      formattedStorage: '12.1 MB',
      latestKeyVersion: 2,
      membersWithLatestKey: 4,
    ),
    ChatAdminChannelHealthItem(
      id: '2',
      name: 'family-budget',
      isPrivate: true,
      memberCount: 3,
      messageCount: 34,
      formattedStorage: '5.8 MB',
      latestKeyVersion: 1,
      membersWithLatestKey: 2,
      membersMissingLatestKey: 1,
      waitingForKeyHolder: true,
    ),
    ChatAdminChannelHealthItem(
      id: '3',
      name: 'old-trip',
      isPrivate: true,
      isAnonymous: true,
      memberCount: 2,
      ownerCount: 0,
      messageCount: 12,
      formattedStorage: '512 KB',
      latestKeyVersion: 1,
      membersWithLatestKey: 2,
      needsOwner: true,
    ),
  ];

  const sampleActivity = [
    ChatAdminActivityItem(
      id: '101',
      channelName: 'old-trip',
      summary: 'Set carol to Owner',
      timestampLabel: '10:15',
      verified: false,
    ),
    ChatAdminActivityItem(
      id: '100',
      channelName: 'family-budget',
      summary: 'ada created key v1',
      timestampLabel: 'Yesterday',
      verified: true,
    ),
  ];

  const sampleMembers = [
    ChatAdminMemberItem(userId: '10', username: 'bob', directChannelCount: 2),
    ChatAdminMemberItem(userId: '11', username: 'carol', directChannelCount: 0),
  ];

  testBothViewports(
    'renders guardrail notice, summary, channel health badges, and transfer action',
    (tester, size) async {
      final transferred = <String>[];
      final tabs = <ChatAdminTab>[];

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: QuarkChatAdminPanel(
              summary: sampleSummary,
              channels: sampleChannels,
              activity: sampleActivity,
              members: sampleMembers,
              selectedTab: ChatAdminTab.channels,
              onSelectTab: tabs.add,
              onTransferOwnership: (ch) => transferred.add(ch.id),
            ),
          ),
        ),
        size: size,
      );

      expect(find.text(QuarkChatAdminPanel.guardrailText), findsOneWidget);
      expect(find.text('3 channels'), findsOneWidget);
      expect(find.text('142 messages'), findsOneWidget);
      expect(find.text('18.4 MB'), findsOneWidget);
      expect(find.text('2 needing attention'), findsOneWidget);

      expect(
        find.byKey(const ValueKey('chat_admin_keys_healthy_1')),
        findsOneWidget,
      );
      expect(find.text('Keys healthy'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_admin_waiting_keys_2')),
        findsOneWidget,
      );
      expect(find.text('Waiting for key grant (1)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_admin_no_owner_3')),
        findsOneWidget,
      );
      expect(find.text('No owner'), findsOneWidget);

      final transferBtn = find.byKey(const ValueKey('chat_admin_transfer_3'));
      await tester.ensureVisible(transferBtn);
      await tester.tap(transferBtn);
      expect(transferred, ['3']);

      final activityTab = find.byKey(const ValueKey('chat_admin_tab_activity'));
      await tester.ensureVisible(activityTab);
      await tester.tap(activityTab);
      expect(tabs, [ChatAdminTab.activity]);

      expectNoClippedText(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'renders activity events with Unverified badge and older-page button',
    (tester, size) async {
      var loadedMore = 0;

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: QuarkChatAdminPanel(
              summary: sampleSummary,
              channels: sampleChannels,
              activity: sampleActivity,
              members: sampleMembers,
              selectedTab: ChatAdminTab.activity,
              hasMoreActivity: true,
              onLoadMoreActivity: () => loadedMore++,
            ),
          ),
        ),
        size: size,
      );

      expect(find.text('Channel events are kept for 90 days.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_admin_unverified_101')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_admin_unverified_100')),
        findsNothing,
      );
      expect(find.text('Unverified'), findsOneWidget);

      final loadMore = find.byKey(
        const ValueKey('chat_admin_load_more_activity'),
      );
      await tester.ensureVisible(loadMore);
      await tester.tap(loadMore);
      expect(loadedMore, 1);

      expectNoClippedText(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'renders members tab and fires remove callback only when in non-default channels',
    (tester, size) async {
      final removed = <String>[];

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: QuarkChatAdminPanel(
              summary: sampleSummary,
              channels: sampleChannels,
              activity: sampleActivity,
              members: sampleMembers,
              selectedTab: ChatAdminTab.members,
              onRemoveMemberFromChannels: (m) => removed.add(m.userId),
            ),
          ),
        ),
        size: size,
      );

      final bobRemove = find.byKey(
        const ValueKey('chat_admin_remove_member_10'),
      );
      final carolRemove = find.byKey(
        const ValueKey('chat_admin_remove_member_11'),
      );
      await tester.ensureVisible(bobRemove);
      await tester.tap(bobRemove);
      expect(removed, ['10']);

      // Carol has directChannelCount == 0, so her button is disabled.
      await tester.ensureVisible(carolRemove);
      await tester.tap(carolRemove);
      expect(removed, ['10']);

      expectNoClippedText(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows loading spinner and retryable error state', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkChatAdminPanel(
        summary: sampleSummary,
        channels: [],
        activity: [],
        members: [],
        isLoading: true,
      ),
    );
    expect(find.byKey(const ValueKey('chat_admin_loading')), findsOneWidget);

    var retried = 0;
    await pumpAt(
      tester,
      QuarkChatAdminPanel(
        summary: sampleSummary,
        channels: const [],
        activity: const [],
        members: const [],
        error: "Couldn't load household chat.",
        onRetry: () => retried++,
      ),
    );
    expect(find.text("Couldn't load household chat."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat_admin_retry')));
    expect(retried, 1);
  });
}
