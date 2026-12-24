import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/quark_section.dart';
import '../models/calendar_holiday_country_option.dart';
import '../settings/settings_row.dart';
import '../theme/quark_tokens.dart';
import 'calendar_holidays_settings/holiday_country_picker_dialog.dart';
import 'calendar_holidays_settings/holiday_country_row.dart';

/// The **Public holidays** settings card under Settings > Apps > Calendar
/// (#4887).
///
/// Lets an admin turn public holidays on in one tap for [suggestedCountry] or
/// pick up to [maxCountries] countries (each with an optional **State,
/// province, or region**), while household members see the active list
/// read-only. Every signed-in person gets their own **Show holidays** switch
/// once at least one country is enabled.
///
/// Data in, callbacks out: loading, error, saving state, catalog options, and
/// household selection are all inputs.
///
/// Key prefixes: `calendar_holidays_turn_on_suggested`,
/// `calendar_holidays_choose_country`, `calendar_holidays_add_country`,
/// `calendar_holidays_row_<index>`, `calendar_holidays_region_<index>`,
/// `calendar_holidays_remove_<index>`, `calendar_holidays_show_toggle`,
/// `calendar_holidays_update_notice`, `calendar_holidays_error`, and
/// `calendar_holidays_retry`.
///
/// ```dart
/// CalendarHolidaysSettings(
///   canEdit: isAdmin,
///   catalog: controller.catalogCountries,
///   selected: controller.selectedEntries,
///   suggestedCountry: controller.suggestedCountry,
///   showHolidays: controller.showHolidays,
///   onAddCountry: controller.addCountry,
///   onSubdivisionChanged: controller.setSubdivision,
///   onRemoveCountry: controller.removeCountryAt,
///   onShowHolidaysChanged: controller.setShowHolidays,
/// );
/// ```
class CalendarHolidaysSettings extends StatelessWidget {
  /// Creates the Public holidays settings card.
  const CalendarHolidaysSettings({
    required this.canEdit,
    required this.catalog,
    required this.selected,
    required this.showHolidays,
    this.suggestedCountry,
    this.isLoading = false,
    this.busy = false,
    this.error,
    this.updateNoticeYear,
    this.maxCountries = 5,
    this.onAddCountry,
    this.onSubdivisionChanged,
    this.onRemoveCountry,
    this.onShowHolidaysChanged,
    this.onRetry,
    super.key,
  });

  /// Whether the signed-in person is an admin who can change household
  /// countries and regions.
  final bool canEdit;

  /// All countries supported by the embedded holiday dataset.
  final List<CalendarHolidayCountryOption> catalog;

  /// The household's currently enabled countries and optional regions.
  final List<CalendarHolidayEntry> selected;

  /// Whether the signed-in person currently shows holidays on their calendar.
  final bool showHolidays;

  /// Country pre-selected from the device's region for one-tap setup, or null.
  final CalendarHolidayCountryOption? suggestedCountry;

  /// Whether initial settings and catalog are still loading.
  final bool isLoading;

  /// Whether a save request is currently in flight.
  final bool busy;

  /// A user-facing error sentence from `Errors.message`, or null.
  final String? error;

  /// When non-null, shows a calm reminder that bundled holiday dates run
  /// through this year and updating Quark adds later years.
  final int? updateNoticeYear;

  /// Maximum number of countries a household can enable at once.
  final int maxCountries;

  /// Called with a country code to add to the household's selection.
  final ValueChanged<String>? onAddCountry;

  /// Called with `(index, subdivisionCode)` when a country's region changes.
  final void Function(int index, String subdivision)? onSubdivisionChanged;

  /// Called with the index of a country removed by an admin.
  final ValueChanged<int>? onRemoveCountry;

  /// Called when the signed-in person toggles their own **Show holidays**
  /// switch.
  final ValueChanged<bool>? onShowHolidaysChanged;

  /// Called by **Try again** when initial loading fails.
  final VoidCallback? onRetry;

  Future<void> _pickCountry(BuildContext context) async {
    final onAdd = onAddCountry;
    if (onAdd == null || catalog.isEmpty) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => HolidayCountryPickerDialog(countries: catalog),
    );
    if (picked != null) onAdd(picked);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final byCode = {for (final c in catalog) c.code: c};
    final suggested = suggestedCountry;
    final error = this.error;

    if (isLoading) {
      return const QuarkSection(
        title: 'Public holidays',
        child: Center(child: QuarkLoader(size: 20)),
      );
    }

    if (error != null && catalog.isEmpty && selected.isEmpty) {
      return QuarkSection(
        title: 'Public holidays',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacingSm,
          children: [
            Text(
              error,
              key: const ValueKey('calendar_holidays_error'),
              style: TextStyle(color: tokens.error),
            ),
            if (onRetry != null)
              FilledButton(
                key: const ValueKey('calendar_holidays_retry'),
                onPressed: onRetry,
                child: const Text('Try again'),
              ),
          ],
        ),
      );
    }

    return QuarkSection(
      title: 'Public holidays',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (selected.isEmpty) ...[
            Text(
              canEdit
                  ? 'Show national and regional public holidays on '
                        "everyone's calendar. Everything works offline on "
                        'your Quark.'
                  : 'Public holidays are turned off. An admin can turn them '
                        'on in Settings.',
              style: TextStyle(color: tokens.secondaryForeground),
            ),
            if (canEdit) ...[
              SizedBox(height: tokens.spacingMd),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  if (suggested != null)
                    FilledButton(
                      key: const ValueKey(
                        'calendar_holidays_turn_on_suggested',
                      ),
                      onPressed: busy || onAddCountry == null
                          ? null
                          : () => onAddCountry!(suggested.code),
                      child: Text(
                        'Turn on public holidays for ${suggested.name}',
                      ),
                    ),
                  if (suggested != null)
                    OutlinedButton(
                      key: const ValueKey('calendar_holidays_choose_country'),
                      onPressed: busy || catalog.isEmpty
                          ? null
                          : () => _pickCountry(context),
                      child: const Text('Choose another country'),
                    )
                  else
                    FilledButton(
                      key: const ValueKey('calendar_holidays_choose_country'),
                      onPressed: busy || catalog.isEmpty
                          ? null
                          : () => _pickCountry(context),
                      child: const Text('Choose a country'),
                    ),
                ],
              ),
            ],
          ] else ...[
            Text(
              canEdit
                  ? 'Shown quietly on every calendar. Holidays are never '
                        'editable and never trigger reminders.'
                  : 'Set by an admin for everyone on this Quark.',
              style: TextStyle(color: tokens.secondaryForeground),
            ),
            SizedBox(height: tokens.spacingSm),
            for (final (index, entry) in selected.indexed) ...[
              if (index > 0) Divider(height: 1, color: tokens.border),
              HolidayCountryRow(
                index: index,
                entry: entry,
                country: byCode[entry.code],
                canEdit: canEdit,
                busy: busy,
                onSubdivisionChanged: onSubdivisionChanged == null
                    ? null
                    : (sub) => onSubdivisionChanged!(index, sub),
                onRemove: onRemoveCountry == null
                    ? null
                    : () => onRemoveCountry!(index),
              ),
            ],
            if (canEdit && selected.length < maxCountries) ...[
              SizedBox(height: tokens.spacingSm),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('calendar_holidays_add_country'),
                  onPressed: busy || catalog.isEmpty
                      ? null
                      : () => _pickCountry(context),
                  icon: const Icon(QuarkIcons.add, size: 18),
                  label: const Text('Add another country'),
                ),
              ),
            ],
            SizedBox(height: tokens.spacingSm),
            Divider(height: 1, color: tokens.border),
            SettingsRow.toggle(
              key: const ValueKey('calendar_holidays_show_toggle'),
              title: const Text('Show holidays'),
              subtitle: const Text(
                'Show public holidays on your calendar across all your '
                'devices.',
              ),
              value: showHolidays,
              onChanged: onShowHolidaysChanged,
            ),
            if (updateNoticeYear != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                'Holiday dates are included through $updateNoticeYear. '
                'Update your Quark for later years.',
                key: const ValueKey('calendar_holidays_update_notice'),
                style: TextStyle(fontSize: 13, color: tokens.mutedForeground),
              ),
            ],
          ],
          if (error != null) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              error,
              key: const ValueKey('calendar_holidays_error'),
              style: TextStyle(color: tokens.error),
            ),
          ],
        ],
      ),
    );
  }
}
