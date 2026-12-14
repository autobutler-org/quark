import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Picks how long a chat conversation keeps its messages before they are
/// deleted for everyone: off, after 7, 30 or 90 days, or a custom number of
/// days from [minDays] to [maxDays].
///
/// The choice lives in the caller: it passes [selectedDays] and [isCustom]
/// and gets each change back through [onChanged]. [currentDays] is what the
/// conversation keeps now, so **Save** stays off until something else is
/// chosen. The dialog does not close itself or warn: on [onSave] the caller
/// checks [needsWarning] and, when it is true, asks with a
/// `QuarkRetentionWarningDialog` before saving. A refusal comes back in as
/// [error], and [isSubmitting] disables both buttons while the change is
/// out.
///
/// Key prefixes: `retention_option_<days>` on each preset (`0` for off),
/// `retention_option_custom`, `retention_custom_field`, `retention_cancel`
/// and `retention_save`.
///
/// ```dart
/// QuarkRetentionDialog(
///   currentDays: channel.retentionDays,
///   selectedDays: days,
///   isCustom: custom,
///   onChanged: (days, {required isCustom}) => setState(() {
///     this.days = days;
///     custom = isCustom;
///   }),
///   onSave: save,
///   onCancel: () => Navigator.of(context).pop(),
/// )
/// ```
class QuarkRetentionDialog extends StatefulWidget {
  /// Creates the picker, starting on [selectedDays].
  const QuarkRetentionDialog({
    required this.currentDays,
    required this.selectedDays,
    required this.onChanged,
    required this.onSave,
    required this.onCancel,
    this.isCustom = false,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// The shortest custom period, in days.
  static const minDays = 1;

  /// The longest custom period, in days: about ten years.
  static const maxDays = 3650;

  /// The periods offered as their own choices, in days.
  static const presets = [7, 30, 90];

  /// [days] as words: `1 day`, `30 days`.
  static String periodLabel(int days) => days == 1 ? '1 day' : '$days days';

  /// The line a conversation shows while it deletes messages after [days].
  static String notice(int days) =>
      'Messages here are deleted after ${periodLabel(days)}';

  /// Whether moving from [fromDays] to [toDays] (0 for off) deletes more
  /// than before: turning it on, or making the period shorter. Only then
  /// does the caller need to warn.
  static bool needsWarning(int fromDays, int toDays) =>
      toDays > 0 && (fromDays <= 0 || toDays < fromDays);

  /// How many days the conversation keeps messages now, 0 for forever.
  final int currentDays;

  /// The period chosen in the dialog, 0 for off.
  final int selectedDays;

  /// Whether **Custom** is chosen, which shows the number field.
  final bool isCustom;

  /// Called with the new period and whether it came from **Custom**. While
  /// the custom field holds something that isn't a whole number from
  /// [minDays] to [maxDays], **Save** is off.
  final void Function(int days, {required bool isCustom}) onChanged;

  /// Called when **Save** is tapped.
  final VoidCallback onSave;

  /// Called when **Cancel** is tapped.
  final VoidCallback onCancel;

  /// Whether the change is being saved. Disables both buttons.
  final bool isSubmitting;

  /// A sentence saying why saving failed, composed by the caller.
  final String? error;

  @override
  State<QuarkRetentionDialog> createState() => _QuarkRetentionDialogState();
}

class _QuarkRetentionDialogState extends State<QuarkRetentionDialog> {
  static const _custom = -1;

  late final TextEditingController _days = TextEditingController(
    text: widget.isCustom && widget.selectedDays > 0
        ? '${widget.selectedDays}'
        : '',
  );

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
  }

  int? get _typed {
    final days = int.tryParse(_days.text.trim());
    return days != null &&
            days >= QuarkRetentionDialog.minDays &&
            days <= QuarkRetentionDialog.maxDays
        ? days
        : null;
  }

  bool get _canSave =>
      !widget.isSubmitting &&
      (!widget.isCustom || _typed != null) &&
      widget.selectedDays != widget.currentDays;

  void _choose(int? value) {
    if (value == null) return;
    if (value != _custom) {
      widget.onChanged(value, isCustom: false);
      return;
    }
    if (_days.text.isEmpty && widget.selectedDays > 0) {
      _days.text = '${widget.selectedDays}';
    }
    widget.onChanged(_typed ?? widget.selectedDays, isCustom: true);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final typedWrong =
        widget.isCustom && _days.text.isNotEmpty && _typed == null;
    final choices = [
      (0, 'Off: keep messages'),
      for (final days in QuarkRetentionDialog.presets)
        (days, 'After ${QuarkRetentionDialog.periodLabel(days)}'),
    ];
    return AlertDialog(
      scrollable: true,
      title: const Text('Auto-delete messages'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Choose how long messages stay here. Older messages are '
              'deleted for everyone, with their photos and files.',
            ),
            SizedBox(height: tokens.spacingSm),
            RadioGroup<int>(
              groupValue: widget.isCustom ? _custom : widget.selectedDays,
              onChanged: widget.isSubmitting ? (_) {} : _choose,
              child: Column(
                children: [
                  for (final (days, label) in choices)
                    RadioListTile<int>(
                      key: ValueKey('retention_option_$days'),
                      contentPadding: EdgeInsets.zero,
                      value: days,
                      title: Text(label),
                    ),
                  const RadioListTile<int>(
                    key: ValueKey('retention_option_custom'),
                    contentPadding: EdgeInsets.zero,
                    value: _custom,
                    title: Text('Custom'),
                  ),
                ],
              ),
            ),
            if (widget.isCustom)
              TextField(
                key: const ValueKey('retention_custom_field'),
                controller: _days,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Number of days',
                  helperText:
                      'A whole number from ${QuarkRetentionDialog.minDays} '
                      'to ${QuarkRetentionDialog.maxDays}',
                  errorText: typedWrong
                      ? 'Type a whole number from '
                            '${QuarkRetentionDialog.minDays} to '
                            '${QuarkRetentionDialog.maxDays}'
                      : null,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) {
                  setState(() {});
                  if (_typed case final days?) {
                    widget.onChanged(days, isCustom: true);
                  }
                },
              ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(error, style: TextStyle(color: tokens.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('retention_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('retention_save'),
          onPressed: _canSave ? widget.onSave : null,
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Save'),
        ),
      ],
    );
  }
}
