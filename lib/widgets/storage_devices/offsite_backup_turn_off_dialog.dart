import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks an admin to confirm turning the off-site copy off, with their login
/// password. When the Quark refuses, the sentence is shown under the password
/// and the dialog stays open, with the copy still on. Pops with true once it
/// is off, or nothing on Cancel.
///
/// Keys: `offsite_turn_off_password`, `offsite_turn_off_error`,
/// `offsite_turn_off_cancel` and `offsite_turn_off_confirm`.
class OffsiteBackupTurnOffDialog extends StatefulWidget {
  /// Creates the dialog over [turnOff].
  const OffsiteBackupTurnOffDialog({required this.turnOff, super.key});

  /// Turns the copy off with the admin's login password, throwing what the
  /// Quark refused with.
  final Future<void> Function({required String password}) turnOff;

  @override
  State<OffsiteBackupTurnOffDialog> createState() =>
      _OffsiteBackupTurnOffDialogState();
}

class _OffsiteBackupTurnOffDialogState
    extends State<OffsiteBackupTurnOffDialog> {
  final _password = TextEditingController();
  bool _working = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    final password = _password.text;
    if (password.isEmpty || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await widget.turnOff(password: password);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _error = Errors.message(error, 'turn off the off-site copy');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = _error;
    return QuarkWidget.alertDialog(
      title: const Text('Turn off the copy away from home?'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Quark will stop copying and forget the keys for your storage. '
            'What is already there stays until you delete it with your '
            'storage provider. Keep your Backup Recovery Key if you want to '
            'be able to open it.',
          ),
          SizedBox(height: tokens.spacingMd),
          TextField(
            key: const ValueKey('offsite_turn_off_password'),
            controller: _password,
            enabled: !_working,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Your login password',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _confirm(),
          ),
          if (error != null) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              error,
              key: const ValueKey('offsite_turn_off_error'),
              style: TextStyle(color: tokens.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('offsite_turn_off_cancel'),
          onPressed: _working ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('offsite_turn_off_confirm'),
          style: FilledButton.styleFrom(
            backgroundColor: tokens.error,
            foregroundColor: tokens.errorForeground,
          ),
          onPressed: _working || _password.text.isEmpty ? null : _confirm,
          child: _working
              ? const QuarkLoader(size: 20)
              : const Text('Turn off'),
        ),
      ],
    );
  }
}
