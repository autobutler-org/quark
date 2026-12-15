import 'package:flutter/foundation.dart';

/// How a device reaches this Quark and checks it is the real one, from
/// `GET /api/v0/identity/connect` (#3217). Nothing in it is secret.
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

  /// [homeAddress] with the ID, which Settings shows as a QR code.
  final String pairingLink;
}
