import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/utils/calendar_print_document.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Hands a page builder to the platform's print dialog, under [name].
typedef PrintPdfFn =
    Future<void> Function(
      Future<Uint8List> Function(PdfPageFormat format) build,
      String name,
    );

/// Loads the fonts a printout is drawn in.
typedef LoadPrintThemeFn = Future<pw.ThemeData> Function();

/// The platform's print dialog, through the `printing` package: the
/// browser's on the web, the system's on a desktop, and the share sheet's
/// print on a phone. Saving as a PDF is one of their choices.
Future<void> printCalendarPdf(
  Future<Uint8List> Function(PdfPageFormat format) build,
  String name,
) => Printing.layoutPdf(onLayout: build, name: name);

/// Geist, the app's own type, so a title in any Latin script prints rather
/// than the PDF's built-in Helvetica, which lacks most of them.
Future<pw.ThemeData> loadCalendarPrintTheme() async {
  Future<pw.Font> font(String cut) async => pw.Font.ttf(
    await rootBundle.load('packages/quark_widgets/fonts/Geist-$cut.ttf'),
  );
  return pw.ThemeData.withFont(
    base: await font('Regular'),
    bold: await font('Bold'),
    italic: await font('Italic'),
  );
}

/// The Calendar page's Print (#4867): [CalendarPrintDialog] over what
/// [calendar] has on show, and the printout once Print is tapped.
///
/// App-side because it reads [calendar], the bundled fonts and the platform's
/// print dialog. It prints the events the page already shows, narrowed to
/// the person filter, so nothing goes to the Quark. Month is offered only on
/// the Month view, where the whole month is loaded; every view prints as a
/// list. Times follow the device's 12 or 24 hour setting, and event colors
/// are the light theme's, for white paper.
///
/// It closes itself once the print dialog is done, and stays open with the
/// reason when building or printing failed.
class CalendarPrintDialogHost extends StatefulWidget {
  /// Creates the dialog over [calendar].
  const CalendarPrintDialogHost({
    required this.calendar,
    this.printPdf = printCalendarPdf,
    this.loadTheme = loadCalendarPrintTheme,
    super.key,
  });

  /// What is on show.
  final CalendarController calendar;

  /// Opens the print dialog; a fake in tests.
  final PrintPdfFn printPdf;

  /// Loads the fonts; a fake in tests.
  final LoadPrintThemeFn loadTheme;

  @override
  State<CalendarPrintDialogHost> createState() =>
      _CalendarPrintDialogHostState();
}

class _CalendarPrintDialogHostState extends State<CalendarPrintDialogHost> {
  late CalendarPrintLayout _layout = _canPrintMonth
      ? CalendarPrintLayout.month
      : CalendarPrintLayout.list;
  bool _large = false;
  late bool _includeHolidays = _canIncludeHolidays;
  bool _printing = false;
  Object? _error;

  CalendarController get _calendar => widget.calendar;

  bool get _canPrintMonth => _calendar.view == CalendarView.month;

  bool get _canIncludeHolidays => _calendar.holidays.visible;

  List<CalendarDayEvents> get _days =>
      calendarPrintDays(_calendar.view, _calendar.anchor, _calendar.agenda);

  String get _owner =>
      calendarPrintOwner(mine: _calendar.mineOnly, person: _calendar.person);

  String get _span => _layout == CalendarPrintLayout.month
      ? CalendarLabels.monthTitle(_calendar.anchor)
      : calendarPrintSpan(_calendar.anchor, _days);

  Future<void> _print() async {
    setState(() {
      _printing = true;
      _error = null;
    });
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final layout = _layout;
    final large = _large;
    final holidays = _canIncludeHolidays && _includeHolidays
        ? _calendar.viewHolidays
        : const <CalendarHolidayItem>[];
    final anchor = _calendar.anchor;
    final days = layout == CalendarPrintLayout.month ? _calendar.agenda : _days;
    final owner = _owner;
    final firstWeekday = _calendar.firstWeekday;
    final colors = [
      for (final color in QuarkTokens.light.eventColors) color.toARGB32(),
    ];
    try {
      final theme = await widget.loadTheme();
      await widget.printPdf(
        (format) => buildCalendarPrintDocument(
          layout: layout,
          anchor: anchor,
          days: days,
          holidays: holidays,
          owner: owner,
          format: format,
          firstWeekday: firstWeekday,
          largePrint: large,
          use24Hour: use24Hour,
          eventColors: colors,
          householdEventColor: QuarkTokens.light.householdEventColor.toARGB32(),
          theme: theme,
        ).save(),
        '$owner, $_span',
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _printing = false;
          _error = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return CalendarPrintDialog(
      subject: '$_owner, $_span',
      layout: _layout,
      largePrint: _large,
      canPrintMonth: _canPrintMonth,
      canIncludeHolidays: _canIncludeHolidays,
      includeHolidays: _includeHolidays,
      isPrinting: _printing,
      error: error == null ? null : Errors.message(error, 'print the calendar'),
      onLayoutChanged: (value) => setState(() => _layout = value),
      onLargePrintChanged: (value) => setState(() => _large = value),
      onIncludeHolidaysChanged: (value) =>
          setState(() => _includeHolidays = value),
      onPrint: _print,
      onCancel: () => Navigator.of(context).pop(),
    );
  }
}
