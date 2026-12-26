import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_admin_controller.dart';
import 'package:quark/models/chat_admin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Modal dialog for handing over or assigning full Owner permissions on a named
/// channel to an active household account (#3555, #5553).
class ChatTransferOwnershipDialog extends StatefulWidget {
  /// Creates the ownership transfer picker dialog for [channelName].
  const ChatTransferOwnershipDialog({
    required this.channelId,
    required this.channelName,
    required this.members,
    required this.controller,
    super.key,
  });

  /// Target named channel id.
  final int channelId;

  /// Target named channel display name.
  final String channelName;

  /// Active household accounts eligible to receive ownership.
  final List<ChatAdminMemberOverview> members;

  /// Active household chat admin controller.
  final ChatAdminController controller;

  @override
  State<ChatTransferOwnershipDialog> createState() =>
      _ChatTransferOwnershipDialogState();
}

class _ChatTransferOwnershipDialogState
    extends State<ChatTransferOwnershipDialog> {
  late int? _selectedUserId = widget.members.isEmpty
      ? null
      : widget.members.first.userId;

  Future<void> _submit() async {
    final userId = _selectedUserId;
    if (userId == null) return;
    final ok = await widget.controller.transferOwnership(
      widget.channelId,
      userId: userId,
    );
    if (ok && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final tokens = QuarkTokens.of(context);
      final err = widget.controller.actionError;
      final isSaving = widget.controller.isSaving;

      return AlertDialog(
        title: Text('Transfer ownership of #${widget.channelName}'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingMd,
            children: [
              Text(
                'Grants full Owner permissions to the chosen account and '
                'records a visible channel event so members see the handover.',
                style: TextStyle(
                  color: tokens.secondaryForeground,
                  fontSize: 13,
                ),
              ),
              if (widget.members.isEmpty)
                Text(
                  'No active household accounts are available.',
                  style: TextStyle(color: tokens.mutedForeground, fontSize: 13),
                )
              else
                QuarkDropdownField<int>(
                  key: const ValueKey('chat_transfer_owner_dropdown'),
                  labelText: 'New owner',
                  initialValue: _selectedUserId,
                  items: [
                    for (final m in widget.members)
                      DropdownMenuItem<int>(
                        value: m.userId,
                        child: Text(m.username),
                      ),
                  ],
                  onChanged: isSaving
                      ? null
                      : (val) => setState(() => _selectedUserId = val),
                ),
              if (err != null)
                Text(
                  Errors.message(err, 'transfer channel ownership'),
                  key: const ValueKey('chat_transfer_owner_error'),
                  style: TextStyle(color: tokens.error, fontSize: 13),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('chat_transfer_owner_cancel'),
            onPressed: isSaving ? null : () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('chat_transfer_owner_confirm'),
            onPressed: isSaving || _selectedUserId == null ? null : _submit,
            child: isSaving
                ? const QuarkLoader(size: 18)
                : const Text('Transfer ownership'),
          ),
        ],
      );
    },
  );
}
