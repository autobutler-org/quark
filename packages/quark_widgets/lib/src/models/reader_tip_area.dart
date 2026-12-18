import 'package:flutter/widgets.dart';

/// One tap or navigation area drawn by `QuarkReaderTips` (#4916): its key
/// suffix [id], its plain-words [label], an optional [regionLabel] spoken by a
/// screen reader before [label], an optional [icon], and its relative width
/// [flex].
@immutable
class ReaderTipArea {
  /// Creates a tip area shown across the reading surface.
  const ReaderTipArea({
    required this.id,
    required this.label,
    this.regionLabel,
    this.icon,
    this.flex = 1,
  }) : assert(flex > 0, 'flex must be positive');

  /// Short identifier appended to the `reader_tips_area_` widget key prefix.
  final String id;

  /// Plain-words description of what tapping or using this area does.
  final String label;

  /// Optional location name spoken ahead of [label] in screen-reader
  /// announcements, such as `'Left side'`, `'Middle'`, or `'Right side'`.
  final String? regionLabel;

  /// Optional icon drawn above [label].
  final IconData? icon;

  /// Relative horizontal width of this area inside the overlay row.
  final int flex;

  @override
  bool operator ==(Object other) =>
      other is ReaderTipArea &&
      other.id == id &&
      other.label == label &&
      other.regionLabel == regionLabel &&
      other.icon == icon &&
      other.flex == flex;

  @override
  int get hashCode => Object.hash(id, label, regionLabel, icon, flex);
}
