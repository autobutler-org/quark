import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../models/chat_system_notice_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_chat_system_notice_list/system_notice_row.dart';

/// A channel's local system notices from the Quark itself (#3566, #5551),
/// rendered distinctly from end-to-end encrypted member messages.
///
/// Each row displays its subsystem icon (`Backups`, `Updates`, `Sharing`, or
/// `Calendar`), summary, timestamp, and an explicit caption reading
/// [unencryptedBadgeText] (`System notice · Not end-to-end encrypted`). When
/// [canManage] is true and [onOpenSettings] is supplied, a **Notice settings**
/// button sits at the top so an admin can enable or disable notices, choose
/// the target channel, and toggle categories.
///
/// Key prefixes: `chat_system_notices_settings` on the admin settings button,
/// `chat_system_notices_info` on the security note,
/// `system_notice_row_<id>` on each notice card,
/// `system_notice_badge_<id>` on each row's unencrypted badge,
/// `chat_system_notices_load_older` on the load-older button,
/// `chat_system_notices_loading` on the loader,
/// `chat_system_notices_error` on the error text, and
/// `chat_system_notices_empty` on the empty state.
///
/// ```dart
/// QuarkChatSystemNoticeList(
///   notices: controller.items,
///   canManage: controller.canManage,
///   onOpenSettings: openNoticeSettings,
/// );
/// ```
class QuarkChatSystemNoticeList extends StatelessWidget {
  /// Creates a list of [notices].
  const QuarkChatSystemNoticeList({
    required this.notices,
    this.canManage = false,
    this.onOpenSettings,
    this.hasMore = false,
    this.isLoadingMore = false,
    this.onLoadOlder,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// Server-originated system notices for the channel, newest first.
  final List<ChatSystemNoticeItem> notices;

  /// Whether the signed-in account is an admin who can change notice settings.
  final bool canManage;

  /// Opens the household system notice settings form when [canManage] is true.
  final VoidCallback? onOpenSettings;

  /// Whether older notices exist beyond the current page.
  final bool hasMore;

  /// Whether older notices are currently loading.
  final bool isLoadingMore;

  /// Loads the next page of older notices when [hasMore] is true.
  final VoidCallback? onLoadOlder;

  /// Whether the initial notice list is loading.
  final bool isLoading;

  /// Caller-composed user-facing error sentence, or null.
  final String? error;

  /// Explicit badge/caption shown on every system notice.
  static const String unencryptedBadgeText =
      'System notice · Not end-to-end encrypted';

  /// Label on the admin settings button.
  static const String settingsButtonLabel = 'Notice settings';

  /// Empty-state headline when a channel has no system notices.
  static const String emptyTitle = 'No system notices in this channel';

  /// Empty-state explanation.
  static const String emptyHint =
      'When turned on by an admin, this Quark posts local backup, update, '
      'sharing, and calendar status notices here.';

  /// Security explanation shown at the top of the sheet.
  static const String infoNoteText =
      'System notices come from this Quark itself and are not end-to-end '
      'encrypted. Member messages stay end-to-end encrypted.';

  static const ButtonStyle _minTargetStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(
      Size(kMinInteractiveDimension, kMinInteractiveDimension),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onOpenSettings = canManage ? this.onOpenSettings : null;
    final onLoadOlder = hasMore ? this.onLoadOlder : null;

    return ListView(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      children: [
        if (onOpenSettings != null && !(notices.isEmpty && isLoading))
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingXs,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                key: const ValueKey('chat_system_notices_settings'),
                style: _minTargetStyle,
                onPressed: onOpenSettings,
                icon: const Icon(QuarkIcons.settings_outlined, size: 18),
                label: const Text(settingsButtonLabel),
              ),
            ),
          ),
        const QuarkInfoNote(
          key: ValueKey('chat_system_notices_info'),
          text: infoNoteText,
        ),
        if (error != null)
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              error,
              key: const ValueKey('chat_system_notices_error'),
              style: TextStyle(color: tokens.error),
            ),
          )
        else if (notices.isEmpty && isLoading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: QuarkLoader(key: ValueKey('chat_system_notices_loading')),
            ),
          )
        else if (notices.isEmpty)
          const EmptyStateWidget(
            key: ValueKey('chat_system_notices_empty'),
            icon: QuarkIcons.notifications_outlined,
            headline: emptyTitle,
            subtext: emptyHint,
          )
        else ...[
          for (final item in notices)
            SystemNoticeRow(
              key: ValueKey('system_notice_row_${item.id}'),
              item: item,
            ),
          if (onLoadOlder != null)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingMd,
                vertical: tokens.spacingXs,
              ),
              child: Center(
                child: TextButton(
                  key: const ValueKey('chat_system_notices_load_older'),
                  style: _minTargetStyle,
                  onPressed: isLoadingMore ? null : onLoadOlder,
                  child: isLoadingMore
                      ? const QuarkLoader(size: 18)
                      : const Text('Load older notices'),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
