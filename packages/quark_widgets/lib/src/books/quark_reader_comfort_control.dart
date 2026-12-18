import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/reading_ruler.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';
import 'quark_reader_comfort_control/reader_ruler_choice_row.dart';
import 'quark_reader_comfort_control/reader_ruler_color_row.dart';

/// The "Comfort" section of a book reader's "Text and page" panel (#4913):
/// a "Reading ruler" switch and, when enabled, controls for its style (tinted
/// band or dimmed outside), height (1, 2, or 3 lines), color (derived from
/// [palette]), and strength.
///
/// It holds no settings of its own; every change reports a new
/// [ReadingRulerSettings] through [onChanged].
///
/// Key prefixes: `reader_ruler` on the switch, `reader_ruler_style_<name>`,
/// `reader_ruler_lines_<n>`, `reader_ruler_color_<name>`, and
/// `reader_ruler_strength_<name>`.
///
/// ```dart
/// QuarkReaderComfortControl(
///   settings: settings.readingRuler,
///   palette: readerPalette,
///   onChanged: controller.setReadingRuler,
/// );
/// ```
class QuarkReaderComfortControl extends StatelessWidget {
  /// Creates the Comfort section for [settings].
  const QuarkReaderComfortControl({
    required this.settings,
    required this.onChanged,
    this.palette,
    this.label = 'Comfort',
    super.key,
  });

  /// The current reading ruler settings.
  final ReadingRulerSettings settings;

  /// Called with updated settings whenever a control changes.
  final ValueChanged<ReadingRulerSettings> onChanged;

  /// The active reader palette used to preview ruler colors; null falls back
  /// to the current [QuarkTokens].
  final QuarkReaderPalette? palette;

  /// The section heading.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final activePalette = palette ?? QuarkReaderPalette.fromTokens(tokens);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        SwitchListTile(
          key: const ValueKey('reader_ruler'),
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(QuarkIcons.straighten_outlined),
          title: const Text('Reading ruler'),
          subtitle: const Text('Keep your place on the line you are reading.'),
          value: settings.enabled,
          onChanged: (enabled) =>
              onChanged(settings.copyWith(enabled: enabled)),
        ),
        if (settings.enabled) ...[
          ReaderRulerChoiceRow<ReadingRulerStyle>(
            label: 'Style',
            keyPrefix: 'reader_ruler_style',
            selected: settings.style,
            options: [
              for (final style in ReadingRulerStyle.values)
                (value: style, label: style.label, keySuffix: style.name),
            ],
            onChanged: (style) => onChanged(settings.copyWith(style: style)),
          ),
          ReaderRulerChoiceRow<int>(
            label: 'Height',
            keyPrefix: 'reader_ruler_lines',
            selected: settings.lines,
            options: [
              for (final count in ReadingRulerSettings.lineChoices)
                (
                  value: count,
                  label: count == 1 ? '1 line' : '$count lines',
                  keySuffix: '$count',
                ),
            ],
            onChanged: (lines) => onChanged(settings.copyWith(lines: lines)),
          ),
          ReaderRulerColorRow(
            palette: activePalette,
            value: settings.color,
            onChanged: (color) => onChanged(settings.copyWith(color: color)),
          ),
          ReaderRulerChoiceRow<ReadingRulerStrength>(
            label: 'Strength',
            keyPrefix: 'reader_ruler_strength',
            selected: settings.strength,
            options: [
              for (final strength in ReadingRulerStrength.values)
                (
                  value: strength,
                  label: strength.label,
                  keySuffix: strength.name,
                ),
            ],
            onChanged: (strength) =>
                onChanged(settings.copyWith(strength: strength)),
          ),
        ],
      ],
    );
  }
}
