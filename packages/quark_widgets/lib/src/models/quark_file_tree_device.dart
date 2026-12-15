import 'package:material_ui/material_ui.dart';

/// One storage device a `QuarkFileTree` row is on, drawn as a dot in [color].
///
/// The caller picks [color] with `DeviceTag.colorsFor`, so the tree's dots
/// match the device tags in the Files list and grid.
class QuarkFileTreeDevice {
  /// Creates a device named [name] drawn in [color].
  const QuarkFileTreeDevice({required this.name, required this.color});

  /// The device's display name, read by a screen reader ("On USB stick").
  final String name;

  /// The device's color.
  final Color color;
}
