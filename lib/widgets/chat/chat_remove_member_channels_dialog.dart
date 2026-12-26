import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_admin_controller.dart';
import 'package:quark/models/chat_admin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Confirmation dialog for removing a household account from all non-default
/// named channels, with an optional ownership handover picker for channels
/// where the account is the sole owner (#3555, #5553).
class ChatRemoveMemberChannelsDialog extends StatefulWidget {
  /// Creates the confirmation dialog for [member].
  const ChatRemoveMemberChannelsDialog({
    required this.member,
    required this.otherMembers,
    required this.controller,
    super.key,
  });

  /// Account being removed from all non-default named channels.
  final ChatAdminMemberOverview member;

  /// Other active household accounts eligible to receive ownership handover.
  final List<ChatAdminMemberOverview> otherMembers;

  /// Active household chat admin controller.
  final ChatAdminController controller;

  @override
  State<ChatRemoveMemberChannelsDialog> createState() =>
      _ChatRemoveMemberChannelsDialogState();
}

class _ChatRemoveMemberChannelsDialogState
    extends State<ChatRemoveMemberChannelsDialog> {
  static const int _noHandover = 0;
  int _handoverUserId = _noHandover;

  Future<void> _submit() async {
    final ok = await widget.controller.removeUserFromChannels(
      widget.member.userId,
      transferOwnershipToUserId: _handoverUserId == _noHandover
          ? null
          : _handoverUserId,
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
      final count = widget.member.directChannelCount;
      final countLabel = count == 1 ? '1 channel' : '$count channels';

      return AlertDialog(
        title: Text('Remove ${widget.member.username} from channels?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingMd,
            children: [
              Text(
                'Removes ${widget.member.username} from $countLabel (leaving '
                '#general and direct messages untouched), drops their sealed '
                'key grants there, and records visible removal events.',
                style: TextStyle(
                  color: tokens.secondaryForeground,
                  fontSize: 13,
                ),
              ),
              if (widget.otherMembers.isNotEmpty)
                QuarkDropdownField<int>(
                  key: const ValueKey('chat_remove_handover_dropdown'),
                  labelText: 'Hand over sole-owned channels to (optional)',
                  initialValue: _handoverUserId,
                  items: [
                    const DropdownMenuItem<int>(
                      value: _noHandover,
                      child: Text('No handover'),
                    ),
                    for (final other in widget.otherMembers)
                      DropdownMenuItem<int>(
                        value: other.userId,
                        child: Text(other.username),
                      ),
                  ],
                  onChanged: isSaving
                      ? null
                      : (val) => setState(
                          () => _handoverUserId = val ?? _noHandover,
                        ),
                ),
              if (err != null)
                Text(
                  Errors.message(err, 'remove the member from channels'),
                  key: const ValueKey('chat_remove_member_error'),
                  style: TextStyle(color: tokens.error, fontSize: 13),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('chat_remove_member_cancel'),
            onPressed: isSaving ? null : () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('chat_remove_member_confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: tokens.error,
              foregroundColor: tokens.errorForeground,
            ),
            onPressed: isSaving ? null : _submit,
            child: isSaving
                ? const QuarkLoader(size: 18)
                : const Text('Remove from channels'),
          ),
        ],
      );
    },
  );
}
