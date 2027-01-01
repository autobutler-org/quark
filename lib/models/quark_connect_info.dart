// cspell:ignore EFGH IJKL MNOP
import 'package:flutter/foundation.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/server_identity.dart';

/// How a device reaches this Quark and checks it is the real one, from
/// `GET /api/v1/identity/connect` (#3217). Nothing in it is secret.
@immutable
class QuarkConnectInfo {
  /// Creates the info.
  const QuarkConnectInfo({
    required this.homeAddress,
    required this.fingerprint,
    required this.pairingLink,
  });

  /// Reads the endpoint's answer.
  factory QuarkConnectInfo.fromJson(Map<String, dynamic> json) =>
      QuarkConnectInfo(
        homeAddress: json['homeAddress'] as String? ?? '',
        fingerprint: json['fingerprint'] as String? ?? '',
        pairingLink: json['pairingLink'] as String? ?? '',
      );

  /// The Quark's address on the local network, such as `https://quark.local`.
  final String homeAddress;

  /// The Quark's ID, the short code of its server identity key.
  final String fingerprint;

  /// [homeAddress] with the ID, which Settings writes out for a laptop.
  final String pairingLink;

  /// The same address and ID in the app's own scheme, which Settings shows as
  /// a QR code so a phone's camera opens it in the Quark app (#6091):
  /// `quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP`. It falls back
  /// to [pairingLink] when [homeAddress] or [fingerprint] cannot make one.
  String get appLink {
    final id = normalizeQuarkId(fingerprint);
    final uri = id == null
        ? null
        : PairingLink(address: homeAddress, quarkId: id).toAppUri();
    return uri?.toString() ?? pairingLink;
  }
}
