import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The "Only I can see this" switch in `CalendarEventEditor` (#4840).
///
/// When [onChanged] is null the switch is disabled; [note] explains either why
/// it is off limits (an unowned event or one naming other people) or confirms
/// the private state.
///
/// Key prefixes: `event_private` on the switch and `event_private_note` on the
/// note underneath.
class EventPrivateSwitch extends StatelessWidget {
  /// Creates the privacy switch row.
  const EventPrivateSwitch({
    required this.value,
    this.onChanged,
    this.note,
    super.key,
  });

  /// Whether the event is marked private.
  final bool value;

  /// Called when toggled. Null disables the switch.
  final ValueChanged<bool>? onChanged;

  /// Optional explanatory line shown under the switch.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final enabled = onChanged != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          onTap: enabled ? () => onChanged!(!value) : null,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          child: Row(
            spacing: 10,
            children: [
              MergeSemantics(
                child: Semantics(
                  label: 'Only I can see this',
                  child: Switch(
                    key: const ValueKey('event_private'),
                    value: value,
                    onChanged: onChanged,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  'Only I can see this',
                  style: TextStyle(
                    fontSize: 14,
                    color: enabled
                        ? tokens.foreground
                        : tokens.secondaryForeground,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (note != null)
          Text(
            note!,
            key: const ValueKey('event_private_note'),
            style: TextStyle(fontSize: 12, color: tokens.secondaryForeground),
          ),
      ],
    );
  }
}
