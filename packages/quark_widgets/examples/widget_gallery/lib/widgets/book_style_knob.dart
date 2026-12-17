import 'package:material_ui/material_ui.dart';

/// One labeled slider for a reader-style value in `BookViewDemo`.
class BookStyleKnob extends StatelessWidget {
  /// Creates a slider from [min] to [max] showing [label] above it.
  const BookStyleKnob({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    super.key,
  });

  /// The value's name and current reading.
  final String label;

  /// The current value.
  final double value;

  /// The bottom of the range.
  final double min;

  /// The top of the range.
  final double max;

  /// Called with the new value as the slider moves.
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 200,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12)),
        Slider(value: value, min: min, max: max, onChanged: onChanged),
      ],
    ),
  );
}
