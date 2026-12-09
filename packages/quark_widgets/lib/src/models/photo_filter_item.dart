import 'package:flutter/widgets.dart';

/// One filter narrowing the photos on show, as `PhotoFilterBar` lists it:
/// favorites, a tag, or any later kind the caller adds.
@immutable
class PhotoFilterItem {
  /// Creates a filter.
  const PhotoFilterItem({
    required this.id,
    required this.label,
    required this.icon,
  });

  /// The filter's stable identifier, and what the bar's callbacks carry. The
  /// caller picks it, so a tag filter and the favorites filter cannot clash
  /// (`favorites`, `tag:<id>`).
  final String id;

  /// What the chip says.
  final String label;

  /// The glyph before the label.
  final IconData icon;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoFilterItem &&
          other.id == id &&
          other.label == label &&
          other.icon == icon;

  @override
  int get hashCode => Object.hash(id, label, icon);
}
