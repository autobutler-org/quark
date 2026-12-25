import 'package:flutter/foundation.dart';

/// One Bluetooth speaker shown by `BluetoothSpeakerCard` and
/// `BluetoothSpeakerScanList` (#5466): a paired speaker or one a scan found.
@immutable
class BluetoothSpeakerItem {
  /// Creates a speaker entry.
  const BluetoothSpeakerItem({
    required this.id,
    required this.name,
    this.connected = false,
    this.battery,
  });

  /// A stable id for keys, such as the speaker's address. Never shown.
  final String id;

  /// The friendly name to show, such as "Kitchen Speaker".
  final String name;

  /// Whether the speaker is connected and playing from the display.
  final bool connected;

  /// The battery level from 0 to 100, or null when the speaker does not
  /// report one.
  final int? battery;

  @override
  bool operator ==(Object other) =>
      other is BluetoothSpeakerItem &&
      other.id == id &&
      other.name == name &&
      other.connected == connected &&
      other.battery == battery;

  @override
  int get hashCode => Object.hash(id, name, connected, battery);
}
