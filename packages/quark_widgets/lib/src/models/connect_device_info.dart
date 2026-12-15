// cspell:ignore EFGH IJKL MNOP

import 'package:flutter/foundation.dart';

/// How a device reaches a Quark and checks it is the real one, as
/// `ConnectDevicePanel` shows it (#3217). Nothing in it is secret.
@immutable
class ConnectDeviceInfo {
  /// Creates the panel's data.
  const ConnectDeviceInfo({
    required this.address,
    required this.fingerprint,
    required this.pairingLink,
  });

  /// Where the Quark answers at home, such as `https://quark.local`.
  final String address;

  /// The Quark's ID, such as `ABCD-EFGH-IJKL-MNOP`, for people to compare.
  final String fingerprint;

  /// [address] with the ID, the link the QR code holds.
  final String pairingLink;

  @override
  bool operator ==(Object other) =>
      other is ConnectDeviceInfo &&
      other.address == address &&
      other.fingerprint == fingerprint &&
      other.pairingLink == pairingLink;

  @override
  int get hashCode => Object.hash(address, fingerprint, pairingLink);
}
