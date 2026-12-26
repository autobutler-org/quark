import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../core/quark_segmented_choice.dart';
import '../models/chat_household_admin_models.dart';
import '../theme/quark_tokens.dart';
import 'quark_chat_admin_panel/chat_admin_activity_row.dart';
import 'quark_chat_admin_panel/chat_admin_channel_row.dart';
import 'quark_chat_admin_panel/chat_admin_member_row.dart';
import 'quark_chat_admin_panel/chat_admin_summary_strip.dart';

/// Household chat admin overview, bounded 90-day activity record, and member
/// remedies (#3555, #5553).
///
/// Renders the end-to-end encryption privacy guardrail notice ([guardrailText]),
/// household summary totals, and three switchable sections ([selectedTab] in,
/// [onSelectTab] out):
/// - **Channels**: named channels with member count, formatted storage, key and
///   ownership badges (`Keys healthy`, `Waiting for key grant (N)`, `No owner`),
///   and **Transfer ownership**.
/// - **Activity**: named-channel system events with an explicit **Unverified**
///   badge whenever `verified == false`, plus optional older-page loading.
/// - **Members**: active household members with their non-default direct channel
///   counts and **Remove from all channels**.
///
/// Key prefixes: `chat_admin_guardrail_notice` on the privacy guardrail notice,
/// `chat_admin_summary` and `chat_admin_attention_count` on the summary strip,
/// `chat_admin_tab_channels`, `chat_admin_tab_activity`, and
/// `chat_admin_tab_members` on the section tabs, `chat_admin_loading`,
/// `chat_admin_error`, and `chat_admin_retry` on loading and failure states,
/// `chat_admin_channel_row_<id>`, `chat_admin_keys_healthy_<id>`,
/// `chat_admin_waiting_keys_<id>`, `chat_admin_no_owner_<id>`, and
/// `chat_admin_transfer_<id>` on channel rows, `chat_admin_event_row_<id>`,
/// `chat_admin_unverified_<id>`, `chat_admin_activity_retention`, and
/// `chat_admin_load_more_activity` on activity rows, and
/// `chat_admin_member_row_<userId>` and `chat_admin_remove_member_<userId>` on
/// member rows.
///
/// ```dart
/// QuarkChatAdminPanel(
///   summary: controller.summaryData,
///   channels: controller.channelItems,
///   activity: controller.activityItems,
///   members: controller.memberItems,
///   selectedTab: controller.selectedTab,
///   onSelectTab: controller.selectTab,
///   onTransferOwnership: openTransferDialog,
///   onRemoveMemberFromChannels: openRemoveMemberDialog,
/// );
/// ```
class QuarkChatAdminPanel extends StatelessWidget {
  /// Creates the household chat admin panel.
  const QuarkChatAdminPanel({
    required this.summary,
    required this.channels,
    required this.activity,
    required this.members,
    this.selectedTab = ChatAdminTab.channels,
    this.onSelectTab,
    this.onTransferOwnership,
    this.onRemoveMemberFromChannels,
    this.hasMoreActivity = false,
    this.isLoadingMoreActivity = false,
    this.onLoadMoreActivity,
    this.isLoading = false,
    this.isBusy = false,
    this.error,
    this.onRetry,
    super.key,
  });

  /// Exact privacy guardrail notice shown at the top of the panel (#3555).
  static const String guardrailText =
      'Admins see channel metadata and key health, never message text, '
      'direct messages, or reading activity.';

  /// Household totals across named channels.
  final ChatAdminSummaryData summary;

  /// Named channels in display order.
  final List<ChatAdminChannelHealthItem> channels;

  /// Recent named-channel metadata events, newest first.
  final List<ChatAdminActivityItem> activity;

  /// Active household accounts in alphabetical order.
  final List<ChatAdminMemberItem> members;

  /// Currently selected section tab.
  final ChatAdminTab selectedTab;

  /// Called when the user switches between `Channels`, `Activity`, and `Members`.
  final ValueChanged<ChatAdminTab>? onSelectTab;

  /// Opens ownership handover for the chosen channel.
  final ValueChanged<ChatAdminChannelHealthItem>? onTransferOwnership;

  /// Opens confirmation (and optional ownership handover) to remove an account
  /// from all non-default named channels.
  final ValueChanged<ChatAdminMemberItem>? onRemoveMemberFromChannels;

  /// Whether older activity pages are available on the server.
  final bool hasMoreActivity;

  /// Whether an older activity page is currently loading.
  final bool isLoadingMoreActivity;

  /// Loads the next older page of activity events.
  final VoidCallback? onLoadMoreActivity;

  /// Whether the initial overview is loading.
  final bool isLoading;

  /// Disables row actions while a remedy is saving.
  final bool isBusy;

  /// User-facing sentence explaining why loading or saving failed.
  final String? error;

  /// Retries loading after an initial load failure.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onRetry = this.onRetry;
    final onSelectTab = this.onSelectTab;
    final initialEmptyLoad = isLoading && channels.isEmpty && members.isEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QuarkInfoNote(
          key: ValueKey('chat_admin_guardrail_notice'),
          text: guardrailText,
        ),
        SizedBox(height: tokens.spacingSm),
        if (initialEmptyLoad)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(
              child: QuarkLoader(key: ValueKey('chat_admin_loading')),
            ),
          )
        else if (error != null && channels.isEmpty && members.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.spacingMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingSm,
              children: [
                Text(
                  error,
                  key: const ValueKey('chat_admin_error'),
                  style: TextStyle(color: tokens.error, fontSize: 13),
                ),
                if (onRetry != null)
                  OutlinedButton.icon(
                    key: const ValueKey('chat_admin_retry'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: onRetry,
                    icon: const Icon(QuarkIcons.refresh, size: 18),
                    label: const Text('Try again'),
                  ),
              ],
            ),
          )
        else ...[
          ChatAdminSummaryStrip(summary: summary),
          if (error != null) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              error,
              key: const ValueKey('chat_admin_error'),
              style: TextStyle(color: tokens.error, fontSize: 13),
            ),
          ],
          SizedBox(height: tokens.spacingMd),
          QuarkSegmentedChoice<ChatAdminTab>(
            segments: const [
              ButtonSegment(
                value: ChatAdminTab.channels,
                label: Text(
                  'Channels',
                  key: ValueKey('chat_admin_tab_channels'),
                ),
              ),
              ButtonSegment(
                value: ChatAdminTab.activity,
                label: Text(
                  'Activity',
                  key: ValueKey('chat_admin_tab_activity'),
                ),
              ),
              ButtonSegment(
                value: ChatAdminTab.members,
                label: Text('Members', key: ValueKey('chat_admin_tab_members')),
              ),
            ],
            selected: selectedTab,
            onChanged: (tab) => onSelectTab?.call(tab),
          ),
          SizedBox(height: tokens.spacingMd),
          if (selectedTab == ChatAdminTab.channels)
            if (channels.isEmpty)
              const EmptyStateWidget(
                icon: QuarkIcons.forum_outlined,
                headline: 'No named channels',
              )
            else
              DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.background,
                  border: Border.all(color: tokens.border),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < channels.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: tokens.border),
                      ChatAdminChannelRow(
                        channel: channels[i],
                        isBusy: isBusy,
                        onTransferOwnership: onTransferOwnership,
                      ),
                    ],
                  ],
                ),
              )
          else if (selectedTab == ChatAdminTab.activity) ...[
            Text(
              'Channel events are kept for ${summary.retentionDays} days.',
              key: const ValueKey('chat_admin_activity_retention'),
              style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
            ),
            SizedBox(height: tokens.spacingSm),
            if (activity.isEmpty)
              const EmptyStateWidget(
                icon: QuarkIcons.history,
                headline: 'No channel activity yet',
                subtext:
                    'Membership, key, and auto-delete changes across named '
                    'channels appear here.',
              )
            else
              DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.background,
                  border: Border.all(color: tokens.border),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < activity.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: tokens.border),
                      ChatAdminActivityRow(event: activity[i]),
                    ],
                  ],
                ),
              ),
            if (hasMoreActivity && onLoadMoreActivity != null) ...[
              SizedBox(height: tokens.spacingSm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const ValueKey('chat_admin_load_more_activity'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: isLoadingMoreActivity ? null : onLoadMoreActivity,
                  child: isLoadingMoreActivity
                      ? const QuarkLoader(size: 18)
                      : const Text('Load older events'),
                ),
              ),
            ],
          ] else if (members.isEmpty)
            const EmptyStateWidget(
              icon: QuarkIcons.group_outlined,
              headline: 'No active household members',
            )
          else
            DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.background,
                border: Border.all(color: tokens.border),
                borderRadius: BorderRadius.circular(tokens.radiusMd),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < members.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: tokens.border),
                    ChatAdminMemberRow(
                      member: members[i],
                      isBusy: isBusy,
                      onRemoveFromChannels: onRemoveMemberFromChannels,
                    ),
                  ],
                ],
              ),
            ),
        ],
      ],
    );
  }
}
