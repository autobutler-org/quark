import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// The "Dark at night" switch in a book reader's "Text and page" panel
/// (#4859): between [start] and [end] the page is [nightLabel] (Dark or
/// Black), whatever page color is chosen for the day. The times are the
/// device's clock; nothing asks where the reader is.
///
/// While the switch is on, a large "From" and a large "Until" button each
/// open the system time picker, and the time picked comes back through
/// [onStartChanged] or [onEndChanged]. It holds no time of its own.
///
/// Keys: `reader_night` on the switch, `reader_night_start` and
/// `reader_night_end` on the time buttons.
///
/// ```dart
/// QuarkReaderNightControl(
///   enabled: settings.darkAtNight,
///   start: settings.nightStart,
///   end: settings.nightEnd,
///   nightLabel: 'Dark',
///   onEnabledChanged: controller.setDarkAtNight,
///   onStartChanged: controller.setNightStart,
///   onEndChanged: controller.setNightEnd,
/// );
/// ```
class QuarkReaderNightControl extends StatelessWidget {
  /// Creates the control.
  const QuarkReaderNightControl({
    required this.enabled,
    required this.start,
    required this.end,
    required this.onEnabledChanged,
    required this.onStartChanged,
    required this.onEndChanged,
    this.nightLabel = 'Dark',
    super.key,
  });

  /// The height of each time button, larger than the 48dp minimum.
  static const double buttonHeight = 56;

  /// Whether the page turns dark at night.
  final bool enabled;

  /// When night starts.
  final TimeOfDay start;

  /// When night ends.
  final TimeOfDay end;

  /// The name of the page color used at night.
  final String nightLabel;

  /// Called when the switch is flipped.
  final ValueChanged<bool> onEnabledChanged;

  /// Called with the start time picked.
  final ValueChanged<TimeOfDay> onStartChanged;

  /// Called with the end time picked.
  final ValueChanged<TimeOfDay> onEndChanged;

  Future<void> _pick(
    BuildContext context,
    TimeOfDay initial,
    String help,
    ValueChanged<TimeOfDay> onPicked,
  ) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: help,
    );
    if (picked != null) onPicked(picked);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final localizations = MaterialLocalizations.of(context);
    final from = localizations.formatTimeOfDay(start);
    final until = localizations.formatTimeOfDay(end);
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(buttonHeight)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        SwitchListTile(
          key: const ValueKey('reader_night'),
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(QuarkIcons.bedtime),
          title: const Text('Dark at night'),
          subtitle: Text(
            enabled
                ? 'From $from until $until the page is $nightLabel.'
                : 'Turn the page $nightLabel in the evening.',
          ),
          value: enabled,
          onChanged: onEnabledChanged,
        ),
        if (enabled)
          Row(
            spacing: tokens.spacingSm,
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('reader_night_start'),
                  style: style,
                  onPressed: () =>
                      _pick(context, start, 'Dark from', onStartChanged),
                  child: Text('From $from'),
                ),
              ),
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('reader_night_end'),
                  style: style,
                  onPressed: () =>
                      _pick(context, end, 'Dark until', onEndChanged),
                  child: Text('Until $until'),
                ),
              ),
            ],
          ),
      ],
    );
  }
}
