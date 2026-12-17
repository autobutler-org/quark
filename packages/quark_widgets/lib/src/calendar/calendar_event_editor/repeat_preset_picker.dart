import 'package:material_ui/material_ui.dart';

import '../../core/quark_segmented_choice.dart';
import '../../models/calendar_repeat.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_labels.dart';

/// The four repeat presets as one segmented control, with the choice spelled
/// out beneath it ("Every week on Thursday until Oct 31, 2026").
///
/// Key prefixes: `event_repeat_<preset>` on each segment, for example
/// `event_repeat_weekly`.
class RepeatPresetPicker extends StatelessWidget {
  /// Creates the picker showing [value].
  const RepeatPresetPicker({
    required this.value,
    required this.start,
    required this.onChanged,
    this.until,
    super.key,
  });

  /// The chosen preset.
  final CalendarRepeat value;

  /// The first occurrence, which names the weekday or date a preset keeps.
  final DateTime start;

  /// The last date it repeats on, or null for forever.
  final DateTime? until;

  /// Called with the preset picked.
  final ValueChanged<CalendarRepeat> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final help = CalendarLabels.repeatSentence(value, start, until: until);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        QuarkSegmentedChoice<CalendarRepeat>(
          segments: [
            for (final preset in CalendarRepeat.values)
              ButtonSegment(
                value: preset,
                label: Text(
                  CalendarLabels.repeatShort(preset),
                  key: ValueKey('event_repeat_${preset.name}'),
                  maxLines: 1,
                ),
              ),
          ],
          selected: value,
          onChanged: onChanged,
        ),
        if (help.isNotEmpty)
          Text(
            help,
            style: TextStyle(fontSize: 12, color: tokens.secondaryForeground),
          ),
      ],
    );
  }
}
