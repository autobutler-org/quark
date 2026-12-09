import 'package:flutter/foundation.dart';

import 'photo_adjustments.dart';

/// A saved photo edit preset (#4205): a name the person gave and the light
/// and color [adjustments] it applies. It holds slider values only, never a
/// crop, geometry, retouch or markup.
///
/// ```dart
/// final preset = PhotoPreset.fromJson(json);
/// controller.applyPreset(preset);
/// ```
@immutable
class PhotoPreset {
  /// Creates a preset.
  const PhotoPreset({
    required this.id,
    required this.name,
    required this.adjustments,
  });

  /// Reads a preset as the Quark sends it.
  factory PhotoPreset.fromJson(Map<String, dynamic> json) => PhotoPreset(
    id: json['id'] as String,
    name: json['name'] as String,
    adjustments: PhotoAdjustments.fromJson(
      (json['adjustments'] as Map?)?.cast<String, dynamic>() ?? const {},
    ),
  );

  /// The preset's id, which never changes.
  final String id;

  /// What the person called it.
  final String name;

  /// The slider values it applies.
  final PhotoAdjustments adjustments;

  /// A copy called [name].
  PhotoPreset renamed(String name) =>
      PhotoPreset(id: id, name: name, adjustments: adjustments);

  @override
  bool operator ==(Object other) =>
      other is PhotoPreset &&
      other.id == id &&
      other.name == name &&
      other.adjustments == adjustments;

  @override
  int get hashCode => Object.hash(id, name, adjustments);

  @override
  String toString() => 'PhotoPreset($id, $name, $adjustments)';
}
