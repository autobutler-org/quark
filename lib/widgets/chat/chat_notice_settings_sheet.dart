import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_system_notices_controller.dart';
import 'package:quark/models/chat_system_notice.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the admin household system notice configuration sheet (#3566, #5551).
Future<ChatSystemNoticeSettings?> showChatNoticeSettingsSheet(
  BuildContext context, {
  required ChatSystemNoticesController notices,
  required List<ChatNoticeChannelOption> channels,
}) => showQuarkSheet<ChatSystemNoticeSettings>(
  context,
  title: 'System notice settings',
  scrollable: false,
  builder: (sheetContext) => ChatNoticeSettingsSheet(
    notices: notices,
    channels: channels,
    onCancel: () => Navigator.of(sheetContext).pop(),
    onSaved: (saved) => Navigator.of(sheetContext).pop(saved),
  ),
);

/// Stateful sheet host around `QuarkChatNoticeSettingsForm` (#3566, #5551) that
/// loads household notice settings from [notices], holds local form edits, and
/// commits them via [ChatSystemNoticesController.saveSettings]. Until the
/// settings have loaded nothing can be changed or saved.
class ChatNoticeSettingsSheet extends StatefulWidget {
  /// Creates the notice settings sheet body.
  const ChatNoticeSettingsSheet({
    required this.notices,
    required this.channels,
    this.onSaved,
    this.onCancel,
    super.key,
  });

  /// System notices controller owning settings fetches and updates.
  final ChatSystemNoticesController notices;

  /// Eligible named, non-DM, non-anonymous target channels.
  final List<ChatNoticeChannelOption> channels;

  /// Called with the saved settings when Save succeeds.
  final ValueChanged<ChatSystemNoticeSettings>? onSaved;

  /// Called when Cancel is tapped.
  final VoidCallback? onCancel;

  @override
  State<ChatNoticeSettingsSheet> createState() =>
      _ChatNoticeSettingsSheetState();
}

class _ChatNoticeSettingsSheetState extends State<ChatNoticeSettingsSheet>
    with SafeSetStateMixin {
  bool _seeded = false;
  bool _enabled = false;
  String? _selectedChannelId;
  ChatNoticeCategoriesData _categories = const ChatNoticeCategoriesData();

  @override
  void initState() {
    super.initState();
    // The sheet underneath listens to the same controller, so it can only be
    // told of a change once this build is over.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.notices.clearSettingsError();
      if (!_seeded) unawaited(widget.notices.loadSettings());
    });
  }

  void _seedFrom(ChatSystemNoticeSettings settings) {
    _seeded = true;
    _enabled = settings.enabled;
    _selectedChannelId = '${settings.channelId}';
    _categories = settings.categories;
  }

  Future<void> _save() async {
    final channelIdStr = _selectedChannelId ?? widget.channels.firstOrNull?.id;
    final channelId = int.tryParse(channelIdStr ?? '');
    if (channelId == null || channelId <= 0) return;
    final saved = await widget.notices.saveSettings(
      enabled: _enabled,
      channelId: channelId,
      categories: _categories,
    );
    if (!mounted || saved == null) return;
    widget.onSaved?.call(saved);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.notices,
    builder: (context, _) {
      if (!_seeded) {
        if (widget.notices.settings case final loaded?) _seedFrom(loaded);
      }
      final err = widget.notices.settingsError;
      final channels = [
        ...widget.channels,
        if (widget.notices.settings case final s?
            when s.channelName.isNotEmpty &&
                !widget.channels.any((c) => c.id == '${s.channelId}'))
          ChatNoticeChannelOption(id: '${s.channelId}', name: s.channelName),
      ];
      return QuarkChatNoticeSettingsForm(
        enabled: _enabled,
        selectedChannelId: _selectedChannelId,
        channels: channels,
        categories: _categories,
        isLoading: !_seeded && widget.notices.isLoadingSettings,
        isSaving: widget.notices.isSavingSettings,
        error: err == null
            ? null
            : Errors.message(
                err,
                _seeded ? 'save notice settings' : 'load the notice settings',
              ),
        onEnabledChanged: _seeded
            ? (next) => setStateSafely(() => _enabled = next)
            : null,
        onChannelChanged: _seeded
            ? (next) => setStateSafely(() => _selectedChannelId = next)
            : null,
        onCategoriesChanged: _seeded
            ? (next) => setStateSafely(() => _categories = next)
            : null,
        onCancel: widget.onCancel,
        onSave: _seeded ? () => unawaited(_save()) : null,
      );
    },
  );
}
