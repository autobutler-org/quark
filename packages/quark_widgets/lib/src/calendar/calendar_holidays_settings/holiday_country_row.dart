import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_dropdown_field.dart';
import '../../models/calendar_holiday_country_option.dart';
import '../../theme/quark_tokens.dart';

/// One enabled country row inside `CalendarHolidaysSettings` (#4887), with an
/// optional **State, province, or region** dropdown for admins and a plain
/// read-only summary for household members.
///
/// Key prefixes: `calendar_holidays_row_<index>`,
/// `calendar_holidays_region_<index>`, and `calendar_holidays_remove_<index>`.
class HolidayCountryRow extends StatelessWidget {
  /// Creates a row for [entry] at [index].
  const HolidayCountryRow({
    required this.index,
    required this.entry,
    required this.country,
    required this.canEdit,
    required this.busy,
    this.onSubdivisionChanged,
    this.onRemove,
    super.key,
  });

  /// Position of this country in the household's selection.
  final int index;

  /// The stored country + optional subdivision choice.
  final CalendarHolidayEntry entry;

  /// Matching catalog option, or null if unknown.
  final CalendarHolidayCountryOption? country;

  /// Whether the signed-in person may change or remove this country.
  final bool canEdit;

  /// Whether a save is currently in flight.
  final bool busy;

  /// Called with the chosen subdivision code (`''` for whole country only).
  final ValueChanged<String>? onSubdivisionChanged;

  /// Called when the admin removes this country.
  final VoidCallback? onRemove;

  String _subdivisionName() {
    if (entry.subdivision.isEmpty) return 'Whole country only';
    final subs = country?.subdivisions ?? const [];
    for (final s in subs) {
      if (s.code == entry.subdivision) return s.name;
    }
    return entry.subdivision;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final countryName = country?.name ?? entry.code;
    final subdivisions = country?.subdivisions ?? const [];
    final hasValidSub =
        entry.subdivision.isEmpty ||
        subdivisions.any((s) => s.code == entry.subdivision);

    return Padding(
      key: ValueKey('calendar_holidays_row_$index'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      countryName,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: tokens.foreground,
                      ),
                    ),
                    if (!canEdit)
                      Text(
                        _subdivisionName(),
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.secondaryForeground,
                        ),
                      ),
                  ],
                ),
              ),
              if (canEdit && onRemove != null)
                IconButton(
                  key: ValueKey('calendar_holidays_remove_$index'),
                  tooltip: 'Remove $countryName',
                  onPressed: busy ? null : onRemove,
                  icon: const Icon(QuarkIcons.delete_outline),
                ),
            ],
          ),
          if (canEdit && subdivisions.isNotEmpty) ...[
            SizedBox(height: tokens.spacingXs),
            KeyedSubtree(
              key: ValueKey((entry.code, entry.subdivision, busy)),
              child: QuarkDropdownField<String>(
                key: ValueKey('calendar_holidays_region_$index'),
                labelText: 'State, province, or region',
                initialValue: hasValidSub ? entry.subdivision : '',
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('Whole country only'),
                  ),
                  for (final sub in subdivisions)
                    DropdownMenuItem(value: sub.code, child: Text(sub.name)),
                ],
                onChanged: busy || onSubdivisionChanged == null
                    ? null
                    : (value) {
                        if (value != null) onSubdivisionChanged!(value);
                      },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
