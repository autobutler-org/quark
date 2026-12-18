import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/reading_goals.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Dialog for setting, editing, or clearing optional daily and yearly reading
/// goals on the Books Insights tab (#4919).
///
/// Leaving a field empty turns that goal off. Validation matches the Quark's
/// bounds (`1..1440` minutes/day and `1..1000` books/year), and save failures
/// are worded with [Errors.message].
///
/// Key prefixes: `reading_goals_daily_field` and `reading_goals_yearly_field`
/// on the inputs, `reading_goals_daily_clear` and `reading_goals_yearly_clear`
/// on the inline clear buttons, `reading_goals_cancel` on Cancel, and
/// `reading_goals_save` on Save.
class ReadingGoalsDialog extends StatefulWidget {
  /// Creates a dialog pre-filled with [initial] goals.
  const ReadingGoalsDialog({
    required this.initial,
    required this.onSave,
    super.key,
  });

  /// Shows the dialog and returns `true` when [onSave] succeeds.
  static Future<bool> show(
    BuildContext context, {
    required ReadingGoals initial,
    required Future<void> Function(ReadingGoals goals) onSave,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => ReadingGoalsDialog(initial: initial, onSave: onSave),
      ) ??
      false;

  /// Current goals used to pre-fill the two fields.
  final ReadingGoals initial;

  /// Persists the updated goals; throws when the Quark refuses the update.
  final Future<void> Function(ReadingGoals goals) onSave;

  @override
  State<ReadingGoalsDialog> createState() => _ReadingGoalsDialogState();
}

class _ReadingGoalsDialogState extends State<ReadingGoalsDialog> {
  late final TextEditingController _dailyController = TextEditingController(
    text: widget.initial.dailyMinutes?.toString() ?? '',
  );
  late final TextEditingController _yearlyController = TextEditingController(
    text: widget.initial.yearlyBooks?.toString() ?? '',
  );

  String? _dailyError;
  String? _yearlyError;
  Object? _saveError;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _dailyController.addListener(_onTextChanged);
    _yearlyController.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    setState(() {
      _dailyError = null;
      _yearlyError = null;
      _saveError = null;
    });
  }

  @override
  void dispose() {
    _dailyController.dispose();
    _yearlyController.dispose();
    super.dispose();
  }

  (int?, String?) _parseField(String raw, int max, String rangeError) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return (null, null);
    final value = int.tryParse(trimmed);
    if (value == null || value < 1 || value > max) {
      return (null, rangeError);
    }
    return (value, null);
  }

  Future<void> _submit() async {
    final (daily, dailyErr) = _parseField(
      _dailyController.text,
      ReadingGoals.maxDailyMinutes,
      Errors.dailyReadingGoalRange,
    );
    final (yearly, yearlyErr) = _parseField(
      _yearlyController.text,
      ReadingGoals.maxYearlyBooks,
      Errors.yearlyReadingGoalRange,
    );
    if (dailyErr != null || yearlyErr != null) {
      setState(() {
        _dailyError = dailyErr;
        _yearlyError = yearlyErr;
      });
      return;
    }

    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.onSave(
        ReadingGoals(dailyMinutes: daily, yearlyBooks: yearly),
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final saveError = _saveError;
    return AlertDialog(
      title: const Text('Reading goals'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingMd,
            children: [
              Text(
                'Both goals are optional. Leave a field blank to turn that '
                'goal off.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              TextField(
                key: const ValueKey('reading_goals_daily_field'),
                controller: _dailyController,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Daily goal (minutes)',
                  hintText: 'Off (e.g. 30)',
                  errorText: _dailyError,
                  suffixIcon: _dailyController.text.isEmpty
                      ? null
                      : IconButton(
                          key: const ValueKey('reading_goals_daily_clear'),
                          tooltip: 'Clear daily goal',
                          onPressed: _saving ? null : _dailyController.clear,
                          icon: const Icon(QuarkIcons.close, size: 18),
                        ),
                ),
              ),
              TextField(
                key: const ValueKey('reading_goals_yearly_field'),
                controller: _yearlyController,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _saving ? null : _submit(),
                decoration: InputDecoration(
                  labelText: 'Yearly goal (books)',
                  hintText: 'Off (e.g. 12)',
                  errorText: _yearlyError,
                  suffixIcon: _yearlyController.text.isEmpty
                      ? null
                      : IconButton(
                          key: const ValueKey('reading_goals_yearly_clear'),
                          tooltip: 'Clear yearly goal',
                          onPressed: _saving ? null : _yearlyController.clear,
                          icon: const Icon(QuarkIcons.close, size: 18),
                        ),
                ),
              ),
              if (saveError != null)
                Text(
                  Errors.message(saveError, 'save your reading goals'),
                  key: const ValueKey('reading_goals_error'),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: tokens.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('reading_goals_cancel'),
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('reading_goals_save'),
          onPressed: _saving ? null : _submit,
          child: _saving ? const QuarkLoader(size: 16) : const Text('Save'),
        ),
      ],
    );
  }
}
