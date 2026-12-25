import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import '../theme/quark_tokens.dart';
import 'settings_row.dart';

/// The Settings section for the morning summary: a switch for an alert on
/// this phone each morning saying what is on today, and, while it is on, the
/// time it comes.
///
/// The values are the caller's: [enabled] and [timeLabel] in, [onChanged]
/// and [onPickTime] out. A null [onChanged] disables the switch, as while
/// the value is loading. [note] is a line under the rows, for when the phone
/// does not allow the alerts; the caller words it.
///
/// Keys: `settings_morning_summary` on the switch row,
/// `settings_morning_summary_time` on the time row, and
/// `settings_morning_summary_note` on the note.
///
/// ```dart
/// MorningSummarySetting(
///   enabled: summary.enabled,
///   timeLabel: '7:30 AM',
///   onChanged: summary.setEnabled,
///   onPickTime: pickTime,
/// )
/// ```
class MorningSummarySetting extends StatelessWidget {
  /// Creates the section showing [enabled] at [timeLabel].
  const MorningSummarySetting({
    required this.enabled,
    required this.timeLabel,
    this.embedded = false,
    this.onChanged,
    this.onPickTime,
    this.note,
    super.key,
  });

  /// Whether the summary is on.
  final bool enabled;

  /// When it comes, already worded: "7:30 AM".
  final String timeLabel;

  /// When true, renders the controls directly inside a parent [QuarkSection]
  /// instead of wrapping itself in its own section.
  final bool embedded;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onChanged;

  /// Called when the time row is tapped, to pick another time. Null leaves
  /// the row inert.
  final VoidCallback? onPickTime;

  /// A line under the rows, or null for none.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final note = this.note;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsRow.toggle(
          key: const ValueKey('settings_morning_summary'),
          title: Text(
            embedded
                ? 'Morning summary'
                : "Tell me each morning what's on today",
          ),
          subtitle: const Text(
            "Daily phone alert listing today's reminded events.",
          ),
          value: enabled,
          onChanged: onChanged,
        ),
        if (enabled)
          SettingsRow(
            key: const ValueKey('settings_morning_summary_time'),
            title: const Text('Time'),
            subtitle: Text(timeLabel),
            chevron: true,
            onTap: onPickTime,
          ),
        if (note != null)
          Text(
            note,
            key: const ValueKey('settings_morning_summary_note'),
            style: TextStyle(color: QuarkTokens.of(context).mutedForeground),
          ),
      ],
    );
    if (embedded) return body;
    return QuarkSection(title: 'Morning summary', child: body);
  }
}
