import 'package:flutter/foundation.dart';

/// A TV photos can be shown on, as the cast picker lists it.
@immutable
class CastTarget {
  /// Creates a TV identified by [id].
  const CastTarget({required this.id, required this.name});

  /// The stable identity the picker reports back.
  final String id;

  /// What the TV calls itself, such as "Living room TV".
  final String name;

  @override
  bool operator ==(Object other) =>
      other is CastTarget && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}
