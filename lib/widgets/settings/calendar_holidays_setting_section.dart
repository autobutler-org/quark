import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_holidays_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// App-side Settings section for **Public holidays** under Settings > Apps >
/// Calendar (#4887): wraps `CalendarHolidaysSettings` around
/// [CalendarHolidaysController], reads `AppSettings.instance.isAdmin`, and
/// formats every error through [Errors.message].
class CalendarHolidaysSettingSection extends StatefulWidget {
  /// Creates the Public holidays settings section. A test passes its own
  /// [controller] and [isAdmin].
  const CalendarHolidaysSettingSection({
    this.controller,
    this.isAdmin,
    super.key,
  });

  /// Controller managing household holiday settings and personal visibility.
  final CalendarHolidaysController? controller;

  /// Overrides `AppSettings.instance.isAdmin` for widget tests.
  final bool? isAdmin;

  @override
  State<CalendarHolidaysSettingSection> createState() =>
      _CalendarHolidaysSettingSectionState();
}

class _CalendarHolidaysSettingSectionState
    extends State<CalendarHolidaysSettingSection> {
  late final CalendarHolidaysController _controller =
      widget.controller ?? CalendarHolidaysController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load(includeCatalog: true));
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _toggleVisibility(bool visible) async {
    try {
      await _controller.setShowHolidays(visible);
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          Errors.message(e, visible ? 'show holidays' : 'hide holidays'),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canEdit = widget.isAdmin ?? AppSettings.instance.isAdmin.value;
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        if (!_controller.isAvailable) return const SizedBox.shrink();
        final err = _controller.error;
        return CalendarHolidaysSettings(
          canEdit: canEdit,
          catalog: _controller.catalogCountries,
          selected: _controller.selectedEntries,
          calendars: _controller.catalogCalendars,
          selectedCalendars: _controller.selectedCalendars,
          suggestedCountry: _controller.suggestedCountry,
          showHolidays: _controller.showHolidays,
          isLoading: _controller.isLoading,
          busy: _controller.isSaving,
          error: err == null
              ? null
              : Errors.message(err, 'save public holiday settings'),
          updateNoticeYear: _controller.updateNoticeYear,
          onAddCountry: (code) => unawaited(_controller.addCountry(code)),
          onSubdivisionChanged: (index, sub) =>
              unawaited(_controller.setSubdivision(index, sub)),
          onObservancesChanged: (index, on) =>
              unawaited(_controller.setObservances(index, on)),
          onRemoveCountry: (index) =>
              unawaited(_controller.removeCountryAt(index)),
          onCalendarToggled: (id, on) =>
              unawaited(_controller.setCalendarEnabled(id, on)),
          onShowHolidaysChanged: (on) => unawaited(_toggleVisibility(on)),
          onRetry: () => unawaited(_controller.load(includeCatalog: true)),
        );
      },
    );
  }
}
