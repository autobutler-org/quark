import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/backup_run_item.dart';
import '../theme/quark_tokens.dart';

/// Asks for the Backup Key: the 16 words that open a backup drive on a
/// replacement Quark.
///
/// The form owns only the text field. Every keystroke goes out through
/// [onChanged], and the caller says what it made of the text: how many words
/// are in ([wordsEntered] of [wordsNeeded]) and which are not words of the
/// list ([unknownWords]). [onSubmit] is enabled by the caller, by passing it,
/// once the key is whole. [error] is why the Quark turned the key away.
/// When the newest backup could not be read, [earlierBackups] offers the
/// others and [onTryEarlier] names the one picked.
///
/// Key prefixes: `drive_restore_key_field`, `drive_restore_key_count`,
/// `drive_restore_key_unknown`, `drive_restore_key_error`,
/// `drive_restore_key_submit`, `drive_restore_key_cancel`, and
/// `drive_restore_key_earlier_<id>` on each earlier backup.
///
/// ```dart
/// DriveRestoreKeyForm(
///   driveName: 'Backup A',
///   wordsEntered: 3,
///   unknownWords: const ['zzzz'],
///   onChanged: (typed) {},
///   onSubmit: null,
///   onCancel: () {},
/// )
/// ```
class DriveRestoreKeyForm extends StatefulWidget {
  /// Creates the form for the drive [driveName].
  const DriveRestoreKeyForm({
    required this.driveName,
    required this.wordsEntered,
    required this.onChanged,
    required this.onCancel,
    this.onSubmit,
    this.wordsNeeded = 16,
    this.unknownWords = const [],
    this.error,
    this.isChecking = false,
    this.earlierBackups = const [],
    this.onTryEarlier,
    super.key,
  });

  /// The backup drive's name.
  final String driveName;

  /// How many words the caller counted in the text.
  final int wordsEntered;

  /// How many words a Backup Key has.
  final int wordsNeeded;

  /// The typed words that are not in the word list.
  final List<String> unknownWords;

  /// Why the last check was refused, in the caller's sentence.
  final String? error;

  /// Whether the Quark is checking the key. Disables the form.
  final bool isChecking;

  /// Other backups on the drive to try, after the newest could not be read.
  final List<BackupRunItem> earlierBackups;

  /// Called with the field's text on every change.
  final ValueChanged<String> onChanged;

  /// Called to check the key. Null disables Continue.
  final VoidCallback? onSubmit;

  /// Called when "Set up as new instead" is tapped.
  final VoidCallback onCancel;

  /// Called with the [BackupRunItem.id] of an earlier backup to try.
  final ValueChanged<String>? onTryEarlier;

  @override
  State<DriveRestoreKeyForm> createState() => _DriveRestoreKeyFormState();
}

class _DriveRestoreKeyFormState extends State<DriveRestoreKeyForm> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    final error = widget.error?.trim();
    final unknown = widget.unknownWords;
    final submit = widget.isChecking ? null : widget.onSubmit;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Enter your Backup Key',
          style: theme.textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          'These are the ${widget.wordsNeeded} words you wrote down when '
          'backups were set up on your old Quark. They open '
          '${widget.driveName}.',
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingMd),
        TextField(
          key: const ValueKey('drive_restore_key_field'),
          controller: _controller,
          enabled: !widget.isChecking,
          minLines: 3,
          maxLines: 6,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.none,
          keyboardType: TextInputType.visiblePassword,
          decoration: const InputDecoration(
            labelText: 'Backup Key',
            hintText: 'Type the words with a space between each',
            border: OutlineInputBorder(),
          ),
          onChanged: widget.onChanged,
          onSubmitted: submit == null ? null : (_) => submit(),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          '${widget.wordsEntered} of ${widget.wordsNeeded} words',
          key: const ValueKey('drive_restore_key_count'),
          style: muted,
        ),
        if (unknown.isNotEmpty) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            unknown.length == 1
                ? '"${unknown.first}" is not one of the words. Check its '
                      'spelling.'
                : '${unknown.map((w) => '"$w"').join(', ')} are not words '
                      'of a Backup Key. Check their spelling.',
            key: const ValueKey('drive_restore_key_unknown'),
            style: theme.textTheme.bodySmall?.copyWith(color: tokens.warning),
          ),
        ],
        if (error != null && error.isNotEmpty) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            error,
            key: const ValueKey('drive_restore_key_error'),
            style: theme.textTheme.bodyMedium?.copyWith(color: tokens.error),
          ),
        ],
        for (final backup in widget.earlierBackups) ...[
          SizedBox(height: tokens.spacingSm),
          OutlinedButton(
            key: ValueKey('drive_restore_key_earlier_${backup.id}'),
            onPressed: widget.isChecking || widget.onTryEarlier == null
                ? null
                : () => widget.onTryEarlier!(backup.id),
            child: Text(
              'Try the backup from ${backup.time}',
              textAlign: TextAlign.center,
            ),
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        FilledButton(
          key: const ValueKey('drive_restore_key_submit'),
          onPressed: submit,
          child: widget.isChecking
              ? const QuarkLoader(size: 20)
              : const Text('Continue'),
        ),
        SizedBox(height: tokens.spacingSm),
        TextButton(
          key: const ValueKey('drive_restore_key_cancel'),
          onPressed: widget.isChecking ? null : widget.onCancel,
          child: const Text(
            'Set up as a brand-new Quark instead',
            textAlign: TextAlign.center,
          ),
        ),
        if (widget.isChecking) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            'Checking the backup. This can take a minute.',
            style: muted,
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}
