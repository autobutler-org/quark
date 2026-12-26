import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_admin_controller.dart';
import 'package:quark/models/chat_admin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_remove_member_channels_dialog.dart';
import 'package:quark/widgets/chat/chat_transfer_ownership_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens [ChatHouseholdAdminSheet] in a [QuarkSheet] so a household admin can
/// inspect named-channel storage and key health, review the 90-day metadata
/// activity record, transfer channel ownership, or remove an account from all
/// non-default named channels (#3555, #5553).
Future<void> showChatHouseholdAdminSheet(
  BuildContext context, {
  VoidCallback? onChannelsChanged,
  ChatAdminController Function()? createController,
}) => showQuarkSheet<void>(
  context,
  title: 'Household chat',
  sidePanelOnWide: true,
  builder: (_) => ChatHouseholdAdminSheet(
    onChannelsChanged: onChannelsChanged,
    createController: createController,
  ),
);

/// Hosts `QuarkChatAdminPanel` over a [ChatAdminController], wiring ownership
/// handover and multi-channel removal dialogs and formatting errors through
/// [Errors.message] (#3555, #5553).
class ChatHouseholdAdminSheet extends StatefulWidget {
  /// Creates the household chat admin sheet body.
  const ChatHouseholdAdminSheet({
    this.controller,
    this.createController,
    this.onChannelsChanged,
    super.key,
  });

  /// Optional external controller (not disposed by the sheet when supplied).
  final ChatAdminController? controller;

  /// Optional factory for creating an owned controller in tests.
  final ChatAdminController Function()? createController;

  /// Invoked when an admin remedy changes channel memberships.
  final VoidCallback? onChannelsChanged;

  @override
  State<ChatHouseholdAdminSheet> createState() =>
      _ChatHouseholdAdminSheetState();
}

class _ChatHouseholdAdminSheetState extends State<ChatHouseholdAdminSheet> {
  late final bool _ownsController = widget.controller == null;
  late final ChatAdminController _controller =
      widget.controller ??
      widget.createController?.call() ??
      ChatAdminController(onChannelsChanged: widget.onChannelsChanged);

  @override
  void initState() {
    super.initState();
    if (_controller.overview == null && !_controller.isLoading) {
      unawaited(_controller.load());
    }
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  Future<void> _openTransferDialog(ChatAdminChannelHealthItem channel) async {
    final channelId = int.tryParse(channel.id);
    if (channelId == null) return;
    _controller.clearActionError();
    final members =
        _controller.overview?.members ?? const <ChatAdminMemberOverview>[];
    await showDialog<bool>(
      context: context,
      builder: (_) => ChatTransferOwnershipDialog(
        channelId: channelId,
        channelName: channel.name,
        members: members,
        controller: _controller,
      ),
    );
  }

  Future<void> _openRemoveMemberDialog(ChatAdminMemberItem item) async {
    final userId = int.tryParse(item.userId);
    if (userId == null) return;
    _controller.clearActionError();
    final allMembers =
        _controller.overview?.members ?? const <ChatAdminMemberOverview>[];
    final target = allMembers.where((m) => m.userId == userId).firstOrNull;
    if (target == null) return;
    final others = [
      for (final m in allMembers)
        if (m.userId != userId) m,
    ];
    await showDialog<bool>(
      context: context,
      builder: (_) => ChatRemoveMemberChannelsDialog(
        member: target,
        otherMembers: others,
        controller: _controller,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final loadErr = _controller.loadError;
      return QuarkChatAdminPanel(
        summary: _controller.summaryData,
        channels: _controller.channelItems,
        activity: _controller.activityItems,
        members: _controller.memberItems,
        selectedTab: _controller.selectedTab,
        onSelectTab: _controller.selectTab,
        onTransferOwnership: _openTransferDialog,
        onRemoveMemberFromChannels: _openRemoveMemberDialog,
        hasMoreActivity: _controller.hasMoreActivity,
        isLoadingMoreActivity: _controller.isLoadingMoreEvents,
        onLoadMoreActivity: () => unawaited(_controller.loadMoreEvents()),
        isLoading: _controller.isLoading,
        isBusy: _controller.isSaving,
        error: loadErr == null
            ? null
            : Errors.message(loadErr, 'load household chat'),
        onRetry: () => unawaited(_controller.load()),
      );
    },
  );
}
