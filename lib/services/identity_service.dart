import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Builds the HTTP client used to probe a host's `/api/v1/identity` before it
/// becomes active. Its caller closes what this returns. Overridable in tests.
@visibleForTesting
http.Client Function(String hostAddress) identityProbeHttpClientFactory =
    buildLocalTrustHttpClient;

/// Generates a fresh random challenge for `GET /api/v1/identity`. Overridable
/// in tests.
@visibleForTesting
Uint8List Function() identityChallengeGenerator = _defaultChallengeGenerator;

Uint8List _defaultChallengeGenerator() {
  final random = Random.secure();
  return Uint8List.fromList([
    for (var i = 0; i < quarkIdentityChallengeBytes; i++) random.nextInt(256),
  ]);
}

/// Verifies an Ed25519 detached [signature] over [message] with [publicKey]
/// using libsodium. Overridable in tests.
@visibleForTesting
Future<bool> Function({
  required Uint8List message,
  required Uint8List signature,
  required Uint8List publicKey,
})
identitySignatureVerifier = _defaultSignatureVerifier;

Future<bool> _defaultSignatureVerifier({
  required Uint8List message,
  required Uint8List signature,
  required Uint8List publicKey,
}) async {
  if (publicKey.length != quarkIdentityPublicKeyBytes ||
      signature.length != quarkIdentitySignatureBytes) {
    return false;
  }
  final sodium = (await AccountCrypto.load()).sodium;
  return sodium.crypto.sign.verifyDetached(
    message: message,
    signature: signature,
    publicKey: publicKey,
  );
}

/// Verifies a [PairingLink] against the Quark it points at. Overridable in
/// widget tests.
Future<ServerIdentity> Function(PairingLink link) pairingLinkVerifier =
    IdentityService.verifyPairingLink;

/// Probes a host for its verified server identity (returning null for 404).
/// Overridable in widget tests.
Future<ServerIdentity?> Function(String hostAddress) hostIdentityProbe =
    IdentityService.probeIdentityAt;

/// The Quark's server identity API, `/api/v1/identity` (#3217, #4873).
///
/// The Quark's answers here are diagnostics, never copy for a user, so every
/// failure is a bare `ApiException` or typed identity exception and the UI
/// words it with `Errors`.
class IdentityService with AuthenticatedService {
  IdentityService._();
  static final IdentityService instance = IdentityService._();

  /// The Quark's home address, its ID and the pairing link Settings shows
  /// under Connect a device.
  ///
  /// api: GET /api/v1/identity/connect
  static Future<QuarkConnectInfo> getConnectInfo() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/identity/connect'),
    );
    throwUnlessOk(response, 'load how to connect', serverText: false);
    return QuarkConnectInfo.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Sends a fresh random challenge to `GET /api/v1/identity` at [hostAddress]
  /// without following redirects and verifies the Ed25519 signature (#4873).
  ///
  /// Returns null when [allowUnsupported] is true and the Quark answers 404 or
  /// 401 (too old to implement server identity). Throws
  /// [SignInRedirectException] on 3xx, and [ServerIdentityVerificationException]
  /// on an invalid signature, malformed payload, or unexpected status.
  ///
  /// api: GET /api/v1/identity
  static Future<ServerIdentity?> fetchIdentityAt(
    String hostAddress, {
    http.Client? client,
    bool allowUnsupported = false,
  }) async {
    final challenge = identityChallengeGenerator();
    final response = await _getRawIdentity(
      hostAddress,
      challenge,
      client: client,
    );
    if (allowUnsupported &&
        (response.statusCode == 404 || response.statusCode == 401)) {
      return null;
    }
    final parsed = _parseIdentityResponse(response);
    final verified = await identitySignatureVerifier(
      message: signedIdentityMessage(challenge),
      signature: parsed.signatureBytes,
      publicKey: parsed.publicKeyBytes,
    );
    if (!verified) {
      throw const ServerIdentityVerificationException(
        'identity signature did not verify',
      );
    }
    return ServerIdentity(
      name: parsed.name,
      publicKey: parsed.publicKey,
      quarkId: parsed.quarkId,
    );
  }

  /// Convenience wrapper for probing [hostAddress] where a 404/401 older Quark
  /// returns null.
  static Future<ServerIdentity?> probeIdentityAt(String hostAddress) =>
      fetchIdentityAt(hostAddress, allowUnsupported: true);

  /// Verifies a [PairingLink] against `GET /api/v1/identity` at [link.address]:
  /// checks that the presented public key's Quark ID equals [link.quarkId] and
  /// that its signature over a fresh challenge verifies (#4873).
  ///
  /// Throws a [MessageException] carrying [Errors.pairingQuarkIdMismatch] on
  /// an ID mismatch, [Errors.pairingQuarkIdFailed] when the server cannot
  /// prove its Quark ID, or [SignInRedirectException] on a redirect.
  static Future<ServerIdentity> verifyPairingLink(
    PairingLink link, {
    http.Client? client,
  }) async {
    final challenge = identityChallengeGenerator();
    final response = await _getRawIdentity(
      link.address,
      challenge,
      client: client,
    );
    if (response.statusCode == 404 || response.statusCode == 401) {
      throw MessageException(
        await unreachableMessage([
          link.address,
        ], otherwise: Errors.pairingQuarkIdFailed),
      );
    }
    final _RawIdentityResponse parsed;
    try {
      parsed = _parseIdentityResponse(response);
    } on ServerIdentityVerificationException {
      throw const MessageException(Errors.pairingQuarkIdFailed);
    }
    if (parsed.quarkId != link.quarkId) {
      throw MessageException(
        Errors.pairingQuarkIdMismatch(
          expectedId: link.quarkId,
          presentedId: parsed.quarkId,
        ),
      );
    }
    final verified = await identitySignatureVerifier(
      message: signedIdentityMessage(challenge),
      signature: parsed.signatureBytes,
      publicKey: parsed.publicKeyBytes,
    );
    if (!verified) {
      throw const MessageException(Errors.pairingQuarkIdFailed);
    }
    return ServerIdentity(
      name: parsed.name,
      publicKey: parsed.publicKey,
      quarkId: parsed.quarkId,
    );
  }

  /// Verifies the active saved Quark's identity before `GET /auth/salt` and
  /// `POST /auth/login` (#4873):
  ///
  /// - **Pinned host**: requires a fresh challenge response signed by the
  ///   pinned key. Throws [ServerIdentityMismatchException] when a different
  ///   Quark ID answers, or [ServerIdentityVerificationException] when the
  ///   server cannot prove the pin. Clears any prior mismatch on success.
  /// - **Forgotten host** (after [AppSettings.forgetIdentity]): re-pins if the
  ///   same forgotten key answers with a valid signature; otherwise holds the
  ///   new verified key in [AppSettings.pendingIdentityFor] and throws
  ///   [ServerIdentityUnconfirmedException].
  /// - **Unpinned host** (trust on first use): pins the key the first time
  ///   `/identity` answers with a signature that verifies; leaves 404/401
  ///   (older Quarks) unpinned.
  ///
  /// api: GET /api/v1/identity
  static Future<void> verifyActiveHostForSignIn({http.Client? client}) async {
    final settings = AppSettings.instance;
    final active = settings.activeHostEntry;
    if (active == null) return;

    final hostAddress = active.hostAddress;
    final requestBase = apiBaseUrl;
    final activeClient = client ?? sharedHttpClient;
    final pinnedKey = settings.pinnedIdentityFor(hostAddress);
    final forgottenKey = settings.forgottenIdentityFor(hostAddress);

    if (pinnedKey != null) {
      final expectedId = quarkIdFromPublicKeyBase64(pinnedKey)!;
      final challenge = identityChallengeGenerator();
      final response = await _getRawIdentity(
        requestBase,
        challenge,
        client: activeClient,
      );
      final _RawIdentityResponse parsed;
      try {
        parsed = _parseIdentityResponse(response);
      } on ServerIdentityVerificationException {
        settings.recordIdentityMismatch(hostAddress);
        rethrow;
      }
      if (parsed.publicKey != pinnedKey) {
        settings.recordIdentityMismatch(
          hostAddress,
          presentedId: parsed.quarkId,
        );
        throw ServerIdentityMismatchException(
          expectedId: expectedId,
          presentedId: parsed.quarkId,
        );
      }
      final verified = await identitySignatureVerifier(
        message: signedIdentityMessage(challenge),
        signature: parsed.signatureBytes,
        publicKey: parsed.publicKeyBytes,
      );
      if (!verified) {
        settings.recordIdentityMismatch(hostAddress);
        throw const ServerIdentityVerificationException(
          'pinned identity signature did not verify',
        );
      }
      settings.clearIdentityMismatch(hostAddress);
      return;
    }

    if (forgottenKey != null) {
      final verified = await fetchIdentityAt(
        requestBase,
        client: activeClient,
        allowUnsupported: false,
      );
      if (verified == null) {
        throw const ServerIdentityVerificationException(
          'forgotten host did not answer identity',
        );
      }
      if (await settings.restoreForgottenIdentity(
        hostAddress,
        verified.publicKey,
      )) {
        return;
      }
      settings.recordPendingIdentity(hostAddress, verified.publicKey);
      throw ServerIdentityUnconfirmedException(presentedId: verified.quarkId);
    }

    // Unpinned host: trust on first use; leave 404/401 unpinned.
    final verified = await fetchIdentityAt(
      requestBase,
      client: activeClient,
      allowUnsupported: true,
    );
    if (verified != null) {
      await settings.pinIdentity(hostAddress, verified.publicKey);
    }
  }

  /// Fetches a forgotten Quark's current verified identity so the user can
  /// review and confirm it under Backend hosts (#4873).
  ///
  /// When the Quark answers with the exact same identity it had before
  /// [AppSettings.forgetIdentity], restores the pin and returns
  /// `unchanged: true`. Otherwise records it in [AppSettings.pendingIdentityFor]
  /// and returns `unchanged: false`.
  static Future<({bool unchanged, ServerIdentity identity})>
  fetchPendingIdentityForReview(
    String hostAddress, {
    http.Client? client,
  }) async {
    final verified = await fetchIdentityAt(
      hostAddress,
      client: client,
      allowUnsupported: false,
    );
    if (verified == null) {
      throw const ServerIdentityVerificationException(
        'host did not answer identity',
      );
    }
    final settings = AppSettings.instance;
    if (await settings.restoreForgottenIdentity(
      hostAddress,
      verified.publicKey,
    )) {
      return (unchanged: true, identity: verified);
    }
    settings.recordPendingIdentity(hostAddress, verified.publicKey);
    return (unchanged: false, identity: verified);
  }

  /// Saves or activates the Quark verified from [link] with [identity] pinned
  /// on its [HostEntry] (#4873).
  ///
  /// Refuses to silently overwrite a different existing or forgotten pin at
  /// [link.address], throwing [MessageException] with
  /// [Errors.pairingAlreadyPinned].
  static Future<void> savePairedQuarkHost(
    PairingLink link,
    ServerIdentity identity, {
    String? customName,
  }) async {
    final settings = AppSettings.instance;
    final targetAddress = normalizeHostAddress(link.address);
    final existingIdx = settings.hosts.indexWhere(
      (h) =>
          normalizeHostAddress(
            h.hostAddress,
          ).toLowerCase().replaceAll(RegExp(r'/+$'), '') ==
          targetAddress.toLowerCase().replaceAll(RegExp(r'/+$'), ''),
    );

    if (existingIdx >= 0) {
      final existing = settings.hosts[existingIdx];
      final existingPin = existing.identityPublicKey;
      final forgottenPin = settings.forgottenIdentityFor(existing.hostAddress);
      if (existingPin != null && existingPin != identity.publicKey) {
        throw MessageException(
          Errors.pairingAlreadyPinned(
            expectedId: quarkIdFromPublicKeyBase64(existingPin) ?? '',
            presentedId: identity.quarkId,
          ),
        );
      }
      if (forgottenPin != null && forgottenPin != identity.publicKey) {
        throw MessageException(
          Errors.pairingAlreadyPinned(
            expectedId: quarkIdFromPublicKeyBase64(forgottenPin) ?? '',
            presentedId: identity.quarkId,
          ),
        );
      }
      final preferredName = customName != null && customName.trim().isNotEmpty
          ? customName.trim()
          : (existing.name.isEmpty || existing.name == 'Default') &&
                identity.name.trim().isNotEmpty
          ? identity.name.trim()
          : existing.name;
      if (forgottenPin != null) {
        await settings.restoreForgottenIdentity(
          existing.hostAddress,
          identity.publicKey,
        );
      }
      await settings.updateHost(
        existingIdx,
        HostEntry(
          name: preferredName,
          hostAddress: existing.hostAddress,
          remoteAddress: existing.remoteAddress,
          ownTailnet: existing.ownTailnet,
          household: existing.household,
          nodeName: existing.nodeName,
          identityPublicKey: identity.publicKey,
        ),
      );
      await settings.setActiveIndex(existingIdx);
      return;
    }

    final name = customName != null && customName.trim().isNotEmpty
        ? customName.trim()
        : identity.displayName;
    await settings.addHost(
      HostEntry(
        name: name,
        hostAddress: targetAddress,
        identityPublicKey: identity.publicKey,
      ),
    );
  }

  /// api: none
  static Future<http.Response> _getRawIdentity(
    String hostAddress,
    Uint8List challenge, {
    http.Client? client,
  }) async {
    final uri = _identityUriFor(hostAddress, challenge);
    final ownsClient = client == null;
    final activeClient = client ?? identityProbeHttpClientFactory(hostAddress);
    try {
      final request = http.Request('GET', uri)..followRedirects = false;
      final streamed = await activeClient
          .send(request)
          .timeout(kAuthRequestTimeout);
      final response = await http.Response.fromStream(
        streamed,
      ).timeout(kAuthRequestTimeout);
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw SignInRedirectException(response.statusCode);
      }
      return response;
    } finally {
      if (ownsClient) activeClient.close();
    }
  }

  /// api: none
  static Uri _identityUriFor(String hostAddress, Uint8List challenge) {
    final trimmed = hostAddress.trim();
    final Uri base;
    if (trimmed == '/' || trimmed.isEmpty) {
      base = Uri.base;
    } else if (trimmed == apiBaseUrl) {
      base = apiBaseUri;
    } else {
      base = Uri.parse(normalizeHostAddress(trimmed));
    }
    return base
        .resolve('$apiBasePath/identity')
        .replace(
          queryParameters: {'challenge': encodeIdentityChallenge(challenge)},
        );
  }

  static _RawIdentityResponse _parseIdentityResponse(http.Response response) {
    if (response.statusCode != 200) {
      throw ServerIdentityVerificationException(
        'identity returned HTTP ${response.statusCode}',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const ServerIdentityVerificationException(
        'identity body was not JSON',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const ServerIdentityVerificationException(
        'identity body was not a JSON object',
      );
    }
    final publicKeyRaw = decoded['publicKey'];
    final signatureRaw = decoded['signature'];
    final nameRaw = decoded['name'];
    final fingerprintRaw = decoded['fingerprint'];
    if (publicKeyRaw is! String || signatureRaw is! String) {
      throw const ServerIdentityVerificationException(
        'identity body missing publicKey or signature',
      );
    }
    final publicKeyBytes = decodeIdentityPublicKey(publicKeyRaw);
    if (publicKeyBytes == null) {
      throw const ServerIdentityVerificationException(
        'identity publicKey was invalid',
      );
    }
    final Uint8List signatureBytes;
    try {
      final raw = base64Decode(signatureRaw);
      if (raw.length != quarkIdentitySignatureBytes) {
        throw const ServerIdentityVerificationException(
          'identity signature had wrong length',
        );
      }
      signatureBytes = Uint8List.fromList(raw);
    } on FormatException {
      throw const ServerIdentityVerificationException(
        'identity signature was not valid base64',
      );
    }
    final computedId = quarkIdOf(publicKeyBytes);
    if (fingerprintRaw is String && fingerprintRaw.isNotEmpty) {
      final reportedId = normalizeQuarkId(fingerprintRaw);
      if (reportedId != computedId) {
        throw const ServerIdentityVerificationException(
          'identity fingerprint did not match publicKey',
        );
      }
    }
    return _RawIdentityResponse(
      name: nameRaw is String ? nameRaw : '',
      publicKey: base64Encode(publicKeyBytes),
      publicKeyBytes: publicKeyBytes,
      signatureBytes: signatureBytes,
      quarkId: computedId,
    );
  }
}

class _RawIdentityResponse {
  const _RawIdentityResponse({
    required this.name,
    required this.publicKey,
    required this.publicKeyBytes,
    required this.signatureBytes,
    required this.quarkId,
  });

  final String name;
  final String publicKey;
  final Uint8List publicKeyBytes;
  final Uint8List signatureBytes;
  final String quarkId;
}
