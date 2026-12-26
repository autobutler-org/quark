import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_system_notices_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_notice_settings_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Displays the open channel's local Quark system notices (#3566, #5551) via
/// `QuarkChatSystemNoticeList`, and opens `showChatNoticeSettingsSheet` when an
/// admin taps **Notice settings**.
class ChatSystemNoticesSheet extends StatelessWidget {
  /// Creates the sheet body for [notices].
  const ChatSystemNoticesSheet({
    required this.notices,
    this.channels = const [],
    this.canManage = false,
    this.onSettingsSaved,
    super.key,
  });

  /// Active channel's system notices controller.
  final ChatSystemNoticesController notices;

  /// Eligible named target channels offered in the admin settings sheet.
  final List<ChatNoticeChannelOption> channels;

  /// Whether the signed-in account is an admin who can configure notices.
  final bool canManage;

  /// Optional callback invoked after an admin saves updated notice settings.
  final VoidCallback? onSettingsSaved;

  Future<void> _openSettings(BuildContext context) async {
    final saved = await showChatNoticeSettingsSheet(
      context,
      notices: notices,
      channels: channels,
    );
    if (saved != null) {
      onSettingsSaved?.call();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: notices,
    builder: (context, _) {
      final canConfigure = canManage || (notices.settings?.canManage ?? false);
      final error = notices.error;
      return QuarkChatSystemNoticeList(
        notices: notices.items,
        canManage: canConfigure,
        hasMore: notices.hasMore,
        isLoadingMore: notices.isLoadingMore,
        isLoading: notices.isLoading,
        error: error == null
            ? null
            : Errors.message(error, 'load system notices'),
        onOpenSettings: canConfigure
            ? () => unawaited(_openSettings(context))
            : null,
        onLoadOlder: notices.hasMore
            ? () => unawaited(notices.loadOlder())
            : null,
      );
    },
  );
}
