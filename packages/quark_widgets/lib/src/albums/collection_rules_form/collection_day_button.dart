import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// One end of `CollectionRulesForm`'s date range: a button reading [label]
/// and the day, or "Any day", that opens the date picker, and a clear button
/// once a day is set.
///
/// Key prefixes: `<key>` on the button and `<key>_clear` on the clear
/// button, where `<key>` is [keyPrefix].
class CollectionDayButton extends StatelessWidget {
  /// Creates the button for [day].
  const CollectionDayButton({
    required this.keyPrefix,
    required this.label,
    required this.day,
    required this.onChanged,
    super.key,
  });

  /// What the keys start with.
  final String keyPrefix;

  /// "From" or "To".
  final String label;

  /// The day set, or null for an open end.
  final DateTime? day;

  /// Called with the day picked, or null when cleared.
  final ValueChanged<DateTime?> onChanged;

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final raw = day ?? now;
    final initial = DateTime(raw.year, raw.month, raw.day);
    final defaultFirst = DateTime(1900);
    final defaultLast = DateTime(now.year + 1, 12, 31);
    final firstDate = initial.isBefore(defaultFirst) ? initial : defaultFirst;
    final lastDate = initial.isAfter(defaultLast) ? initial : defaultLast;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (picked != null && context.mounted) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final day = this.day;
    final shown = day == null
        ? 'Any day'
        : MaterialLocalizations.of(context).formatMediumDate(day);
    return Row(
      children: [
        Expanded(
          child: OutlinedButton(
            key: ValueKey(keyPrefix),
            onPressed: () => _pick(context),
            child: Text('$label: $shown', overflow: TextOverflow.ellipsis),
          ),
        ),
        if (day != null)
          IconButton(
            key: ValueKey('${keyPrefix}_clear'),
            tooltip: 'Clear',
            icon: const Icon(QuarkIcons.close),
            onPressed: () => onChanged(null),
          ),
      ],
    );
  }
}
