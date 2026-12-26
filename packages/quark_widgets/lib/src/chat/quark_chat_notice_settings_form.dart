import 'package:material_ui/material_ui.dart';

import '../core/quark_dropdown_field.dart';
import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../models/chat_system_notice_item.dart';
import '../settings/settings_row.dart';
import '../theme/quark_tokens.dart';

/// Admin configuration form for local Quark system notices in chat (#3566, #5551).
///
/// Data in, callbacks out: lets an admin toggle **Post local Quark notices in
/// chat**, pick which named non-anonymous channel receives them (`general` by
/// default), toggle **Backups**, **Updates**, **Sharing**, and **Calendar**,
/// and save.
///
/// Key prefixes: `chat_notice_settings_loading` on the initial loader,
/// `chat_notice_settings_info` on the unencrypted notice explanation,
/// `chat_notice_settings_enabled` on the master switch,
/// `chat_notice_settings_channel` on the target channel dropdown,
/// `chat_notice_settings_category_backup`,
/// `chat_notice_settings_category_updates`,
/// `chat_notice_settings_category_sharing`, and
/// `chat_notice_settings_category_calendar` on the four category switches,
/// `chat_notice_settings_error` on a save or load error sentence,
/// `chat_notice_settings_cancel` on Cancel, and
/// `chat_notice_settings_save` on Save.
///
/// ```dart
/// QuarkChatNoticeSettingsForm(
///   enabled: enabled,
///   selectedChannelId: selectedChannelId,
///   channels: channels,
///   categories: categories,
///   onEnabledChanged: setEnabled,
///   onChannelChanged: setChannelId,
///   onCategoriesChanged: setCategories,
///   onSave: save,
/// );
/// ```
class QuarkChatNoticeSettingsForm extends StatelessWidget {
  /// Creates the household chat notice settings form.
  const QuarkChatNoticeSettingsForm({
    required this.enabled,
    required this.selectedChannelId,
    required this.channels,
    required this.categories,
    this.onEnabledChanged,
    this.onChannelChanged,
    this.onCategoriesChanged,
    this.onSave,
    this.onCancel,
    this.isLoading = false,
    this.isSaving = false,
    this.error,
    super.key,
  });

  /// Whether local Quark system notices are turned on.
  final bool enabled;

  /// Selected target channel id, or null when no channels are loaded yet.
  final String? selectedChannelId;

  /// Eligible named, non-DM, non-anonymous target channels (`general` first).
  final List<ChatNoticeChannelOption> channels;

  /// Per-category toggles (`backup`, `updates`, `sharing`, `calendar`).
  final ChatNoticeCategoriesData categories;

  /// Called when the master switch changes.
  final ValueChanged<bool>? onEnabledChanged;

  /// Called when the admin chooses a different target channel id.
  final ValueChanged<String>? onChannelChanged;

  /// Called with updated category flags when any category switch changes.
  final ValueChanged<ChatNoticeCategoriesData>? onCategoriesChanged;

  /// Saves the current form configuration.
  final VoidCallback? onSave;

  /// Optional cancel callback when presented inside a modal sheet or dialog.
  final VoidCallback? onCancel;

  /// Whether existing settings are still loading.
  final bool isLoading;

  /// Whether a save request is currently in flight.
  final bool isSaving;

  /// Caller-composed user-facing error sentence, or null.
  final String? error;

  /// Label on the master toggle.
  static const String masterToggleLabel = 'Post local Quark notices in chat';

  /// Subtitle under the master toggle.
  static const String masterToggleSubtitle =
      'Posts status lines from this Quark only — no external webhooks';

  /// Label on the target channel dropdown.
  static const String channelPickerLabel = 'Target channel';

  /// Security note clarifying that system notices are plaintext server records.
  static const String securityNoteText =
      'System notices are posted locally by this Quark and are labeled '
      'Not end-to-end encrypted. Member messages stay end-to-end encrypted.';

  static const ButtonStyle _saveButtonStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(88, kMinInteractiveDimension)),
  );

  static const ButtonStyle _cancelButtonStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(72, kMinInteractiveDimension)),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    if (isLoading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: QuarkLoader(key: ValueKey('chat_notice_settings_loading')),
        ),
      );
    }

    final resolvedChannelId = channels.any((c) => c.id == selectedChannelId)
        ? selectedChannelId
        : channels.firstOrNull?.id;
    final controlsInteractive = !isSaving;
    final onCategoriesChanged = this.onCategoriesChanged;
    final onChannelChanged = this.onChannelChanged;
    final error = this.error;

    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const QuarkInfoNote(
            key: ValueKey('chat_notice_settings_info'),
            text: securityNoteText,
          ),
          SizedBox(height: tokens.spacingSm),
          SettingsRow.toggle(
            key: const ValueKey('chat_notice_settings_enabled'),
            title: const Text(masterToggleLabel),
            subtitle: const Text(masterToggleSubtitle),
            value: enabled,
            onChanged: controlsInteractive ? onEnabledChanged : null,
          ),
          SizedBox(height: tokens.spacingMd),
          QuarkDropdownField<String>(
            key: const ValueKey('chat_notice_settings_channel'),
            labelText: channelPickerLabel,
            initialValue: resolvedChannelId,
            items: [
              for (final ch in channels)
                DropdownMenuItem<String>(
                  value: ch.id,
                  child: Text(
                    ch.isDefault ? '# ${ch.name} (default)' : '# ${ch.name}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged:
                controlsInteractive &&
                    channels.isNotEmpty &&
                    onChannelChanged != null
                ? (next) {
                    if (next != null) onChannelChanged(next);
                  }
                : null,
          ),
          SizedBox(height: tokens.spacingMd),
          Text(
            'Categories',
            style: theme.textTheme.titleSmall?.copyWith(
              color: tokens.foreground,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          for (final category in ChatSystemNoticeCategory.values)
            SettingsRow.toggle(
              key: ValueKey(
                'chat_notice_settings_category_${category.wireName}',
              ),
              title: Text(category.displayName),
              subtitle: Text(category.description),
              value: categories.isEnabled(category),
              onChanged: controlsInteractive && onCategoriesChanged != null
                  ? (next) => onCategoriesChanged(
                      categories.withCategory(category, next),
                    )
                  : null,
            ),
          if (error != null) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              error,
              key: const ValueKey('chat_notice_settings_error'),
              style: TextStyle(color: tokens.error, fontSize: 13),
            ),
          ],
          SizedBox(height: tokens.spacingMd),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            children: [
              if (onCancel != null)
                TextButton(
                  key: const ValueKey('chat_notice_settings_cancel'),
                  style: _cancelButtonStyle,
                  onPressed: isSaving ? null : onCancel,
                  child: const Text('Cancel'),
                ),
              FilledButton(
                key: const ValueKey('chat_notice_settings_save'),
                style: _saveButtonStyle,
                onPressed: isSaving || resolvedChannelId == null
                    ? null
                    : onSave,
                child: isSaving
                    ? const QuarkLoader(size: 18)
                    : const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
