import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The units a shift is counted in.
enum PhotoShiftUnit {
  minutes('minutes', Duration(minutes: 1)),
  hours('hours', Duration(hours: 1)),
  days('days', Duration(days: 1));

  const PhotoShiftUnit(this.label, this.size);

  /// How the unit reads after the amount.
  final String label;

  /// One of the unit.
  final Duration size;
}

/// "Move [later ▾] by [1] [hours ▾]", for shifting a selection's dates and
/// keeping the gaps between them (#4174). [amount] is the caller's
/// controller.
///
/// Keys: `adjust_dates_direction`, `adjust_dates_amount` and
/// `adjust_dates_unit`.
class PhotoShiftFields extends StatelessWidget {
  /// Creates the fields.
  const PhotoShiftFields({
    required this.amount,
    required this.unit,
    required this.later,
    required this.onUnitChanged,
    required this.onLaterChanged,
    super.key,
  });

  /// The number typed, a whole count of [unit].
  final TextEditingController amount;

  /// The unit chosen.
  final PhotoShiftUnit unit;

  /// Whether the dates move later rather than earlier.
  final bool later;

  /// Called with the unit picked.
  final ValueChanged<PhotoShiftUnit> onUnitChanged;

  /// Called with the direction picked.
  final ValueChanged<bool> onLaterChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<bool>(
          mouseCursor: WidgetStateMouseCursor.clickable,
          dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
          key: const ValueKey('adjust_dates_direction'),
          initialValue: later,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Move'),
          items: const [
            DropdownMenuItem(value: true, child: Text('Later')),
            DropdownMenuItem(value: false, child: Text('Earlier')),
          ],
          onChanged: (v) {
            if (v != null) onLaterChanged(v);
          },
        ),
        SizedBox(height: tokens.spacingMd),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('adjust_dates_amount'),
                controller: amount,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'By'),
              ),
            ),
            SizedBox(width: tokens.spacingMd),
            Expanded(
              child: DropdownButtonFormField<PhotoShiftUnit>(
                mouseCursor: WidgetStateMouseCursor.clickable,
                dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
                key: const ValueKey('adjust_dates_unit'),
                initialValue: unit,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Unit'),
                items: [
                  for (final u in PhotoShiftUnit.values)
                    DropdownMenuItem(value: u, child: Text(u.label)),
                ],
                onChanged: (v) {
                  if (v != null) onUnitChanged(v);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}
