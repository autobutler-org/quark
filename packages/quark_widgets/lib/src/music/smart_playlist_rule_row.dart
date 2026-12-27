import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/smart_playlist_models.dart';
import '../theme/quark_tokens.dart';

/// One editable rule row inside [SmartPlaylistEditor] (#3001).
///
/// Renders plain-language pickers for [rule]'s field, operator, and value(s),
/// wrapping cleanly on narrow phone viewports without overflowing. Reports
/// every edit through [onChanged] and removal through [onRemove].
///
/// Key prefixes: `smart_playlist_rule_<index>` on the card,
/// `smart_playlist_rule_field_<index>` on the field dropdown,
/// `smart_playlist_rule_op_<index>` on the operator dropdown,
/// `smart_playlist_rule_value_<index>` on the primary value control,
/// `smart_playlist_rule_value2_<index>` on the upper bound for `between` rules,
/// and `smart_playlist_rule_remove_<index>` on the remove button.
///
/// ```dart
/// SmartPlaylistRuleRow(
///   index: 0,
///   rule: const SmartPlaylistRuleDraft(
///     field: SmartPlaylistField.lastPlayed,
///     op: SmartPlaylistOperator.inLastDays,
///     value: '30',
///   ),
///   onChanged: updateRule,
///   onRemove: removeRule,
/// );
/// ```
class SmartPlaylistRuleRow extends StatefulWidget {
  /// Creates an editable row for [rule] at position [index].
  const SmartPlaylistRuleRow({
    required this.index,
    required this.rule,
    required this.onChanged,
    this.onRemove,
    this.disabled = false,
    super.key,
  });

  /// Zero-based position used for stable Probe keys.
  final int index;

  /// Current immutable rule state.
  final SmartPlaylistRuleDraft rule;

  /// Called with the updated rule whenever the user edits any control.
  final ValueChanged<SmartPlaylistRuleDraft> onChanged;

  /// Called when the user removes this rule. Null hides the remove button.
  final VoidCallback? onRemove;

  /// Disables all controls while saving.
  final bool disabled;

  @override
  State<SmartPlaylistRuleRow> createState() => _SmartPlaylistRuleRowState();
}

class _SmartPlaylistRuleRowState extends State<SmartPlaylistRuleRow> {
  static const List<String> _audioFormats = [
    'flac',
    'mp3',
    'opus',
    'ogg',
    'm4a',
    'aac',
    'wav',
    'wma',
  ];

  late final TextEditingController _valueController = TextEditingController(
    text: widget.rule.value,
  );
  late final TextEditingController _secondController = TextEditingController(
    text: widget.rule.secondValue,
  );

  @override
  void didUpdateWidget(covariant SmartPlaylistRuleRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rule.value != _valueController.text) {
      _valueController.value = TextEditingValue(
        text: widget.rule.value,
        selection: TextSelection.collapsed(offset: widget.rule.value.length),
      );
    }
    if (widget.rule.secondValue != _secondController.text) {
      _secondController.value = TextEditingValue(
        text: widget.rule.secondValue,
        selection: TextSelection.collapsed(
          offset: widget.rule.secondValue.length,
        ),
      );
    }
  }

  @override
  void dispose() {
    _valueController.dispose();
    _secondController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final rule = widget.rule;
    final index = widget.index;
    final disabled = widget.disabled;
    final ops = rule.field.supportedOperators;
    final activeOp = ops.contains(rule.op) ? rule.op : ops.first;

    return Container(
      key: ValueKey('smart_playlist_rule_$index'),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Wrap(
        spacing: tokens.spacingSm,
        runSpacing: tokens.spacingSm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 156,
            child: DropdownButtonFormField<SmartPlaylistField>(
              mouseCursor: WidgetStateMouseCursor.clickable,
              dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
              key: ValueKey('smart_playlist_rule_field_$index'),
              initialValue: rule.field,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Field',
                isDense: true,
              ),
              items: [
                for (final f in SmartPlaylistField.values)
                  DropdownMenuItem(value: f, child: Text(f.label)),
              ],
              onChanged: disabled
                  ? null
                  : (next) {
                      if (next == null) return;
                      widget.onChanged(
                        SmartPlaylistRuleDraft(
                          field: next,
                          op: next.defaultOperator,
                          value: next.defaultValue,
                          secondValue: next.defaultSecondValue,
                        ),
                      );
                    },
            ),
          ),
          SizedBox(
            width: 176,
            child: DropdownButtonFormField<SmartPlaylistOperator>(
              mouseCursor: WidgetStateMouseCursor.clickable,
              dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
              key: ValueKey('smart_playlist_rule_op_$index'),
              initialValue: activeOp,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Matches',
                isDense: true,
              ),
              items: [
                for (final o in ops)
                  DropdownMenuItem(value: o, child: Text(o.label)),
              ],
              onChanged: disabled
                  ? null
                  : (next) {
                      if (next == null) return;
                      widget.onChanged(
                        rule.copyWith(
                          op: next,
                          value: next.takesNoValue
                              ? ''
                              : (rule.value.isEmpty
                                    ? rule.field.defaultValue
                                    : rule.value),
                          secondValue: next.takesTwoValues
                              ? (rule.secondValue.isEmpty
                                    ? rule.field.defaultSecondValue
                                    : rule.secondValue)
                              : '',
                        ),
                      );
                    },
            ),
          ),
          if (!activeOp.takesNoValue && rule.field == SmartPlaylistField.loved)
            SizedBox(
              width: 132,
              child: DropdownButtonFormField<String>(
                mouseCursor: WidgetStateMouseCursor.clickable,
                dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('smart_playlist_rule_value_$index'),
                initialValue: rule.value == 'false' ? 'false' : 'true',
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Value',
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(value: 'true', child: Text('Yes')),
                  DropdownMenuItem(value: 'false', child: Text('No')),
                ],
                onChanged: disabled
                    ? null
                    : (next) {
                        if (next != null) {
                          widget.onChanged(rule.copyWith(value: next));
                        }
                      },
              ),
            )
          else if (!activeOp.takesNoValue &&
              rule.field == SmartPlaylistField.rating)
            SizedBox(
              width: 132,
              child: DropdownButtonFormField<String>(
                mouseCursor: WidgetStateMouseCursor.clickable,
                dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('smart_playlist_rule_value_$index'),
                initialValue:
                    const ['1', '2', '3', '4', '5'].contains(rule.value)
                    ? rule.value
                    : '4',
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Stars',
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(value: '5', child: Text('5 stars')),
                  DropdownMenuItem(value: '4', child: Text('4 stars')),
                  DropdownMenuItem(value: '3', child: Text('3 stars')),
                  DropdownMenuItem(value: '2', child: Text('2 stars')),
                  DropdownMenuItem(value: '1', child: Text('1 star')),
                ],
                onChanged: disabled
                    ? null
                    : (next) {
                        if (next != null) {
                          widget.onChanged(rule.copyWith(value: next));
                        }
                      },
              ),
            )
          else if (!activeOp.takesNoValue &&
              rule.field == SmartPlaylistField.format)
            SizedBox(
              width: 132,
              child: DropdownButtonFormField<String>(
                mouseCursor: WidgetStateMouseCursor.clickable,
                dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('smart_playlist_rule_value_$index'),
                initialValue: _audioFormats.contains(rule.value.toLowerCase())
                    ? rule.value.toLowerCase()
                    : 'flac',
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Format',
                  isDense: true,
                ),
                items: [
                  for (final fmt in _audioFormats)
                    DropdownMenuItem(
                      value: fmt,
                      child: Text(fmt.toUpperCase()),
                    ),
                ],
                onChanged: disabled
                    ? null
                    : (next) {
                        if (next != null) {
                          widget.onChanged(rule.copyWith(value: next));
                        }
                      },
              ),
            )
          else if (!activeOp.takesNoValue) ...[
            SizedBox(
              width: activeOp.takesTwoValues ? 96 : 168,
              child: TextField(
                key: ValueKey('smart_playlist_rule_value_$index'),
                controller: _valueController,
                enabled: !disabled,
                keyboardType: rule.field.isNumeric
                    ? TextInputType.number
                    : TextInputType.text,
                decoration: InputDecoration(
                  labelText: activeOp.takesTwoValues
                      ? 'From'
                      : (activeOp == SmartPlaylistOperator.inLastDays ||
                                activeOp == SmartPlaylistOperator.notInLastDays
                            ? 'Days'
                            : 'Value'),
                  isDense: true,
                ),
                onChanged: (next) =>
                    widget.onChanged(rule.copyWith(value: next)),
              ),
            ),
            if (activeOp.takesTwoValues)
              SizedBox(
                width: 96,
                child: TextField(
                  key: ValueKey('smart_playlist_rule_value2_$index'),
                  controller: _secondController,
                  enabled: !disabled,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'To',
                    isDense: true,
                  ),
                  onChanged: (next) =>
                      widget.onChanged(rule.copyWith(secondValue: next)),
                ),
              ),
          ],
          if (widget.onRemove != null)
            IconButton(
              key: ValueKey('smart_playlist_rule_remove_$index'),
              tooltip: 'Remove rule',
              icon: const Icon(QuarkIcons.close, size: 18),
              onPressed: disabled ? null : widget.onRemove,
            ),
        ],
      ),
    );
  }
}
