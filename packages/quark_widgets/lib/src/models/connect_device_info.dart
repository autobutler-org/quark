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
    required this.appLink,
  });

  /// Where the Quark answers at home, such as `https://quark.local`.
  final String address;

  /// The Quark's ID, such as `ABCD-EFGH-IJKL-MNOP`, for people to compare.
  final String fingerprint;

  /// [address] with the ID, such as
  /// `https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP`: the link written
  /// out for a laptop's browser.
  final String pairingLink;

  /// The same address and ID in the app's own scheme, such as
  /// `quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP`: the link the
  /// QR code holds, which a phone's camera opens in the Quark app.
  final String appLink;

  @override
  bool operator ==(Object other) =>
      other is ConnectDeviceInfo &&
      other.address == address &&
      other.fingerprint == fingerprint &&
      other.pairingLink == pairingLink &&
      other.appLink == appLink;

  @override
  int get hashCode => Object.hash(address, fingerprint, pairingLink, appLink);
}
