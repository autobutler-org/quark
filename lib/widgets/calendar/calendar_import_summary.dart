import 'package:material_ui/material_ui.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/utils/ical_import_summary.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What an .ics import did (#4880), shown in the Sync dialog in place of its
/// options once the import finishes: the counts, one sentence for each
/// reason events were left out, and the left-out events worth adding by
/// hand, under their reason, with how many more there are past the ones
/// named.
///
/// App-side because its copy is the app's: the Quark sends reason codes.
///
/// Keys: `calendar_import_summary` on the whole, and
/// `calendar_import_left_out_<i>` on the i-th named event.
class CalendarImportSummary extends StatelessWidget {
  /// Shows [result].
  const CalendarImportSummary({required this.result, super.key});

  /// The import's answer.
  final ICalImportResult result;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final heading = Theme.of(context).textTheme.titleSmall;
    final named = [
      for (final reason in ICalSkipReason.values)
        (
          reason: reason,
          events: result.leftOut.where((e) => e.reason == reason).toList(),
        ),
    ].where((group) => group.events.isNotEmpty);
    var index = 0;
    return Column(
      key: const ValueKey('calendar_import_summary'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${icalImportSummary(result)}.'),
        for (final sentence in icalSkipSentences(result)) ...[
          SizedBox(height: tokens.spacingSm),
          Text(sentence),
        ],
        for (final group in named) ...[
          SizedBox(height: tokens.spacingLg),
          Text(icalLeftOutHeading(group.reason), style: heading),
          SizedBox(height: tokens.spacingSm),
          for (final event in group.events)
            Text(
              icalLeftOutLine(event),
              key: ValueKey('calendar_import_left_out_${index++}'),
            ),
          if (result.skipped(group.reason) - group.events.length case final more
              when more > 0)
            Text('…and $more more'),
        ],
      ],
    );
  }
}
