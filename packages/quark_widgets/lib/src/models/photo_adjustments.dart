import 'package:flutter/foundation.dart';

/// The panel a [PhotoAdjustment] sits in.
enum PhotoAdjustmentGroup {
  /// Brightness and contrast.
  light('Light'),

  /// Hue and saturation.
  color('Color');

  const PhotoAdjustmentGroup(this.label);

  /// The panel's heading.
  final String label;
}

/// One light or color slider (#4204), from -1 to 1 with 0 changing nothing.
///
/// [jsonKey] is the field the Quark's `photoadjustutil.Adjustments` reads it
/// from. What each one does is written in `docs/architecture/photo-edits.md`.
enum PhotoAdjustment {
  /// Brightens or recovers the bright tones.
  highlights('highlights', 'Highlights', PhotoAdjustmentGroup.light),

  /// Lifts or deepens the dark tones.
  shadows('shadows', 'Shadows', PhotoAdjustmentGroup.light),

  /// Moves the white end of the tones.
  whites('whites', 'Whites', PhotoAdjustmentGroup.light),

  /// Moves the black end of the tones.
  blacks('blacks', 'Blacks', PhotoAdjustmentGroup.light),

  /// Brightens parts with dark surroundings and holds back parts with bright
  /// ones.
  localContrast('localContrast', 'Local contrast', PhotoAdjustmentGroup.light),

  /// Raises the saturation of muted colors more than of vivid ones.
  vibrance('vibrance', 'Vibrance', PhotoAdjustmentGroup.color),

  /// Shifts colors toward magenta, or toward green below 0.
  tint('tint', 'Tint', PhotoAdjustmentGroup.color);

  const PhotoAdjustment(this.jsonKey, this.label, this.group);

  /// The field's name in the request the Quark renders from.
  final String jsonKey;

  /// The slider's label.
  final String label;

  /// The panel the slider sits in.
  final PhotoAdjustmentGroup group;
}

/// The light and color adjustments of one edit: a value from -1 to 1 for
/// each [PhotoAdjustment], 0 when the person has not moved it.
///
/// ```dart
/// final lifted = const PhotoAdjustments().withValue(
///   PhotoAdjustment.shadows,
///   0.4,
/// );
/// service.save(lifted.toJson());
/// ```
@immutable
class PhotoAdjustments {
  /// Adjustments that change nothing.
  const PhotoAdjustments() : _values = const {};

  const PhotoAdjustments._(this._values);

  /// Reads the adjustments the Quark sends, as [toJson] writes them. A field
  /// that is missing or not a number is 0, and a value is held to -1 to 1.
  factory PhotoAdjustments.fromJson(Map<String, dynamic> json) {
    var adjustments = const PhotoAdjustments();
    for (final adjustment in PhotoAdjustment.values) {
      final value = json[adjustment.jsonKey];
      if (value is num) {
        adjustments = adjustments.withValue(adjustment, value.toDouble());
      }
    }
    return adjustments;
  }

  /// The values set, each non-zero.
  final Map<PhotoAdjustment, double> _values;

  /// The value of [adjustment], 0 when it is not set.
  double operator [](PhotoAdjustment adjustment) => _values[adjustment] ?? 0;

  /// A copy with [adjustment] at [value], held to -1 to 1.
  PhotoAdjustments withValue(PhotoAdjustment adjustment, double value) {
    final values = Map.of(_values);
    final clamped = value.clamp(-1.0, 1.0);
    if (clamped == 0) {
      values.remove(adjustment);
    } else {
      values[adjustment] = clamped;
    }
    return PhotoAdjustments._(Map.unmodifiable(values));
  }

  /// Whether no adjustment is set, so the photo is unchanged.
  bool get isIdentity => _values.isEmpty;

  /// The adjustments as the Quark reads them, every field present.
  Map<String, double> toJson() => {
    for (final adjustment in PhotoAdjustment.values)
      adjustment.jsonKey: this[adjustment],
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoAdjustments &&
      PhotoAdjustment.values.every((a) => this[a] == other[a]);

  @override
  int get hashCode =>
      Object.hashAll(PhotoAdjustment.values.map((a) => this[a]));

  @override
  String toString() => 'PhotoAdjustments($_values)';
}
