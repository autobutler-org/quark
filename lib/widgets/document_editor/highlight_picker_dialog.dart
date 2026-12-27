import 'package:material_ui/material_ui.dart';

/// Picks a highlight color for the current selection.
///
/// Pops the chosen color, [Colors.transparent] for "Clear", or null when
/// cancelled. Each swatch is a button named for its color.
///
/// Keys: `document_highlight_<color>`, for example
/// `document_highlight_yellow`.
class HighlightPickerDialog extends StatelessWidget {
  const HighlightPickerDialog({super.key});

  static const _colors = <(String, Color)>[
    ('Yellow', Color(0xFFFFEB3B)),
    ('Green', Color(0xFF8BC34A)),
    ('Blue', Color(0xFF4FC3F7)),
    ('Pink', Color(0xFFF48FB1)),
    ('Lavender', Color(0xFFCE93D8)),
    ('Orange', Color(0xFFFFCC80)),
    ('Red', Color(0xFFEF9A9A)),
    ('Cyan', Color(0xFF80DEEA)),
  ];

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Highlight color'),
      content: Wrap(
        children: [
          for (final (name, color) in _colors)
            IconButton(
              key: ValueKey('document_highlight_${name.toLowerCase()}'),
              tooltip: name,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 48, height: 48),
              onPressed: () => Navigator.of(context).pop(color),
              icon: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.black26, width: 1.5),
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(Colors.transparent),
          child: const Text('Clear'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
