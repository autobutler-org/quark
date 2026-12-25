import 'package:material_ui/material_ui.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/offsite_backup_key.dart';
import 'package:quark/utils/offsite_backup_setup.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_widgets/quark_widgets.dart';

enum _Step { form, showKey, confirmKey, password }

/// Sets up or changes the off-site copy (#5387) in up to four steps: where
/// and when ([OffsiteBackupSetupForm]), the new Backup Recovery Key and a
/// check that it was written down ([BackupRecoveryKeyStep]), and the admin's
/// login password. The key steps are skipped when [status]'s bucket already
/// has a key and is not being changed.
///
/// The key is made here and handed to [save] once; nothing else keeps it.
/// When the Quark refuses, the sentence is shown at the password step and
/// Back returns to the form with what was typed still in it. Pops with true
/// once saved, or nothing on Cancel.
///
/// Keys: the two package widgets' own, and `offsite_setup_password`,
/// `offsite_setup_back`, `offsite_setup_save` and `offsite_setup_save_error`
/// on the password step.
class OffsiteBackupSetupDialog extends StatefulWidget {
  /// Creates the dialog over [status], the copy as it is now.
  const OffsiteBackupSetupDialog({
    required this.status,
    required this.save,
    this.generateKey = generateOffsiteBackupKey,
    super.key,
  });

  /// The off-site copy as it is now, or null when it could not be read.
  final OffsiteBackupStatus? status;

  /// Saves the settings with the admin's login password, throwing what the
  /// Quark refused with.
  final Future<void> Function(
    OffsiteBackupSettings settings, {
    required String password,
  })
  save;

  /// Makes the Backup Recovery Key's words. A test passes fixed ones.
  final List<String> Function() generateKey;

  @override
  State<OffsiteBackupSetupDialog> createState() =>
      _OffsiteBackupSetupDialogState();
}

class _OffsiteBackupSetupDialogState extends State<OffsiteBackupSetupDialog> {
  final _password = TextEditingController();
  late final OffsiteBackupSetupValues _initial = offsiteSetupValues(
    widget.status,
  );
  late final List<String> _key = widget.generateKey();
  late final List<int> _checks = pickOffsiteBackupKeyChecks(_key.length);

  _Step _step = _Step.form;
  OffsiteBackupSetupValues _values = const OffsiteBackupSetupValues();
  bool _keyConfirmed = false;
  bool _saving = false;
  String? _keyError;
  String? _saveError;

  bool get _needsKey => offsiteNeedsRecoveryKey(widget.status, _values);

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submitForm(OffsiteBackupSetupValues values) => setState(() {
    _values = values;
    _saveError = null;
    _step = _needsKey && !_keyConfirmed ? _Step.showKey : _Step.password;
  });

  void _confirmKey(List<String> typed) {
    final wrong = firstWrongOffsiteBackupKeyWord(_key, _checks, typed);
    setState(() {
      _keyError = wrong == null
          ? null
          : 'Word $wrong does not match. Check your paper and try again.';
      if (wrong == null) {
        _keyConfirmed = true;
        _step = _Step.password;
      }
    });
  }

  Future<void> _save() async {
    final password = _password.text;
    if (password.isEmpty || _saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.save(
        offsiteSettings(_values, recoveryKey: _needsKey ? _key : const []),
        password: password,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = Errors.message(error, 'set up the off-site copy');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final saveError = _saveError;
    return QuarkWidget.alertDialog(
      title: Text(switch (_step) {
        _Step.form => 'A copy away from home',
        _Step.showKey || _Step.confirmKey => 'Your Backup Recovery Key',
        _Step.password => 'Confirm it is you',
      }),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Kept alive off stage, so Back finds what was typed.
            Offstage(
              offstage: _step != _Step.form,
              child: OffsiteBackupSetupForm(
                initial: _initial,
                keepsStoredKeys:
                    widget.status?.configured == true &&
                    widget.status?.needsAccessKeys != true,
                onSubmit: _submitForm,
                onCancel: () => Navigator.pop(context),
              ),
            ),
            if (_step == _Step.showKey || _step == _Step.confirmKey)
              BackupRecoveryKeyStep(
                words: _key,
                checkIndexes: _checks,
                confirming: _step == _Step.confirmKey,
                error: _keyError,
                onContinue: () => setState(() => _step = _Step.confirmKey),
                onBack: () => setState(() {
                  _keyError = null;
                  _step = _Step.showKey;
                }),
                onConfirm: _confirmKey,
              ),
            if (_step == _Step.password) ...[
              Text(
                _saving
                    ? 'Quark is signing in to your storage. This can take a '
                          'minute.'
                    : 'Enter your Quark login password to save. Quark then '
                          'signs in to your storage to make sure it works.',
              ),
              SizedBox(height: tokens.spacingMd),
              TextField(
                key: const ValueKey('offsite_setup_password'),
                controller: _password,
                enabled: !_saving,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Your login password',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _save(),
              ),
              if (saveError != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  saveError,
                  key: const ValueKey('offsite_setup_save_error'),
                  style: TextStyle(color: tokens.error),
                ),
              ],
              SizedBox(height: tokens.spacingMd),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingXs,
                children: [
                  if (_saving) const QuarkLoader(size: 20),
                  TextButton(
                    key: const ValueKey('offsite_setup_back'),
                    onPressed: _saving
                        ? null
                        : () => setState(() => _step = _Step.form),
                    child: const Text('Back'),
                  ),
                  FilledButton(
                    key: const ValueKey('offsite_setup_save'),
                    onPressed: _saving || _password.text.isEmpty ? null : _save,
                    child: const Text('Save'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
