import 'package:flutter/foundation.dart';

/// What `GET /api/v1/system/bluetooth` reports (#5466): whether this Quark
/// can manage Bluetooth speakers, whether a scan is running, and the A2DP
/// speakers BlueZ knows, paired or found by a scan.
@immutable
class BluetoothStatus {
  /// Creates a status.
  const BluetoothStatus({
    required this.available,
    this.reason,
    this.scanning = false,
    this.devices = const [],
  });

  /// Parses the Quark's JSON.
  factory BluetoothStatus.fromJson(Map<String, dynamic> json) =>
      BluetoothStatus(
        available: json['available'] == true,
        reason: json['reason'] as String?,
        scanning: json['scanning'] == true,
        devices: [
          for (final device in (json['devices'] as List?) ?? const [])
            BluetoothDevice.fromJson(device as Map<String, dynamic>),
        ],
      );

  /// Whether this Quark has a Bluetooth adapter it can manage.
  final bool available;

  /// Why not, when [available] is false: `unsupported_os`, `no_adapter` or
  /// `multi_instance`.
  final String? reason;

  /// Whether a scan for speakers is running.
  final bool scanning;

  /// The speakers BlueZ knows.
  final List<BluetoothDevice> devices;
}

/// One Bluetooth speaker in a [BluetoothStatus].
@immutable
class BluetoothDevice {
  /// Creates a device.
  const BluetoothDevice({
    required this.address,
    required this.name,
    this.paired = false,
    this.connected = false,
    this.battery,
  });

  /// Parses one entry of the Quark's `devices` list.
  factory BluetoothDevice.fromJson(Map<String, dynamic> json) =>
      BluetoothDevice(
        address: json['address'] as String? ?? '',
        name: json['name'] as String? ?? '',
        paired: json['paired'] == true,
        connected: json['connected'] == true,
        battery: (json['battery'] as num?)?.toInt(),
      );

  /// The speaker's address, as `AA:BB:CC:DD:EE:FF`. Never shown on its own.
  final String address;

  /// The speaker's name, as it advertises it.
  final String name;

  /// Whether the speaker is paired with this Quark.
  final bool paired;

  /// Whether the speaker is connected.
  final bool connected;

  /// The battery level from 0 to 100, or null when not reported.
  final int? battery;
}
