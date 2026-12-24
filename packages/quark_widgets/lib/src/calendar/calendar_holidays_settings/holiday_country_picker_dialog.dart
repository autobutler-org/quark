import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/calendar_holiday_country_option.dart';
import '../../theme/quark_tokens.dart';

/// A searchable country picker dialog opened by `CalendarHolidaysSettings`
/// (#4887).
///
/// Key prefixes: `calendar_holidays_country_search` on the search field,
/// `calendar_holidays_country_option_<code>` on each country row, and
/// `calendar_holidays_country_cancel` on Cancel.
class HolidayCountryPickerDialog extends StatefulWidget {
  /// Creates the picker over [countries].
  const HolidayCountryPickerDialog({required this.countries, super.key});

  /// Available countries to choose from.
  final List<CalendarHolidayCountryOption> countries;

  @override
  State<HolidayCountryPickerDialog> createState() =>
      _HolidayCountryPickerDialogState();
}

class _HolidayCountryPickerDialogState
    extends State<HolidayCountryPickerDialog> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final needle = _query.trim().toLowerCase();
    final filtered = needle.isEmpty
        ? widget.countries
        : [
            for (final c in widget.countries)
              if (c.name.toLowerCase().contains(needle) ||
                  c.code.toLowerCase() == needle)
                c,
          ];
    return AlertDialog(
      title: const Text('Choose a country'),
      content: SizedBox(
        width: 400,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('calendar_holidays_country_search'),
              controller: _search,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search countries',
                prefixIcon: Icon(QuarkIcons.search),
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            SizedBox(height: tokens.spacingSm),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        'No countries match',
                        style: TextStyle(color: tokens.mutedForeground),
                      ),
                    )
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: tokens.border),
                      itemBuilder: (context, index) {
                        final country = filtered[index];
                        return ListTile(
                          key: ValueKey(
                            'calendar_holidays_country_option_${country.code}',
                          ),
                          title: Text(country.name),
                          onTap: () => Navigator.of(context).pop(country.code),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('calendar_holidays_country_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
