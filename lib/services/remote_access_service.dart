import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/connection_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show CustomDomainVerificationStatus;

class RemoteAccessStatus {
  /// Whether remote access can be managed on this Quark. False in
  /// multi-instance mode (#2969).
  final bool available;

  /// Why remote access is unavailable, such as `multi_instance`.
  final String? reason;

  /// Whether remote access is on. True only after an admin turned it on and
  /// setup enrolled this Quark. A stored flag from before that is
  /// [needsSetup], and is not on (#3611).
  final bool enabled;

  /// Whether the stored flag is on but setup never enrolled the Quark.
  ///
  /// Settings' Network section offers the setup sheet and does not show remote access
  /// as on. This does not turn remote access on.
  final bool needsSetup;

  /// Whether the Tailscale node has actually joined the tailnet. An enabled
  /// Quark that has not is still connecting, or failing — see [error].
  final bool connected;

  /// Set only when [connected].
  final String? remoteUrl;

  /// The Quark's MagicDNS hostname on the tailnet (without trailing dot),
  /// set when [connected] and reported by tailscaled (#1558).
  final String? dnsName;

  /// The configured tailnet-only custom subdomain, or null when unset (#1558).
  final String? customDomain;

  /// The Quark's last failure to start remote access, for logs only. It is a
  /// Go error's text, so the UI shows [Errors.remoteAccessFailing] instead.
  final String? error;

  /// The Headscale user this Quark enrolled into, set once it has enrolled,
  /// whether or not remote access is on. Support asks for it (#4543).
  final String? household;

  /// The Quark's node on the tailnet, set alongside [household].
  final String? nodeName;

  /// Whose connection service the Quark joins (#5656), or null from a Quark
  /// too old to say.
  final RemoteAccessMode? mode;

  /// The connection service's address, or null from a Quark too old to say.
  final String? controlUrl;

  /// Where an admin signs the Quark in to a network of their own, while it
  /// waits for that. Only an admin is told.
  final String? authUrl;

  /// Whether the Quark recently had to join the connection service afresh, so
  /// each phone has to be opened at home once to work away from home again
  /// (#5903).
  final bool phonesNeedPairing;

  const RemoteAccessStatus({
    required this.enabled,
    this.available = true,
    this.reason,
    this.needsSetup = false,
    this.connected = false,
    this.remoteUrl,
    this.dnsName,
    this.customDomain,
    this.error,
    this.household,
    this.nodeName,
    this.mode,
    this.controlUrl,
    this.authUrl,
    this.phonesNeedPairing = false,
  });

  factory RemoteAccessStatus.fromJson(Map<String, dynamic> json) =>
      RemoteAccessStatus(
        available: json['available'] as bool? ?? true,
        reason: json['reason'] as String?,
        enabled: json['enabled'] as bool? ?? false,
        needsSetup: json['needsSetup'] as bool? ?? false,
        connected: json['connected'] as bool? ?? false,
        remoteUrl: json['remoteUrl'] as String?,
        dnsName: json['dnsName'] as String?,
        customDomain: json['customDomain'] as String?,
        error: json['error'] as String?,
        household: json['household'] as String?,
        nodeName: json['nodeName'] as String?,
        mode: RemoteAccessMode.parse(json['mode'] as String?),
        controlUrl: _nonEmpty(json['controlUrl']),
        authUrl: _nonEmpty(json['authUrl']),
        phonesNeedPairing: json['phonesNeedPairing'] as bool? ?? false,
      );

  static String? _nonEmpty(Object? value) =>
      value is String && value.isNotEmpty ? value : null;
}

/// Whose connection service a Quark joins for remote access (#5656), as
/// `GET` and `PUT /api/v1/settings/remote-access` name it.
enum RemoteAccessMode {
  /// Autobutler's, the default.
  autobutler('autobutler'),

  /// A server someone else runs, which adds phones the way Autobutler's does.
  customHeadscale('custom_headscale'),

  /// A network the household already has. Its devices are added there, never
  /// by the Quark.
  customTailnet('custom_tailnet');

  const RemoteAccessMode(this.wire);

  /// The name in the API.
  final String wire;

  /// The mode the API calls [name], or null for a name this app does not know.
  static RemoteAccessMode? parse(String? name) =>
      values.where((mode) => mode.wire == name).firstOrNull;
}

/// What the Quark's remote-access node is doing, as
/// `GET /api/v1/settings/remote-access/diagnostics` names it (#3613).
enum QuarkNodeState {
  /// Not running.
  stopped,

  /// Asked to start, not yet in touch with the coordination service.
  starting,

  /// Signing in.
  connecting,

  /// Connected.
  connected,

  /// Could not start, or was refused.
  failed;

  /// The state named [name], or [stopped] for a name this app does not know.
  static QuarkNodeState parse(String? name) =>
      values.where((v) => v.name == name).firstOrNull ?? stopped;
}

/// The Quark's remote access in detail, for an admin or support (#3613). It
/// holds no keys, names or addresses: the remote address is only said to be
/// assigned or not, and a failure is a [problem] code.
class RemoteAccessDiagnostics {
  /// Creates the diagnostics.
  const RemoteAccessDiagnostics({
    this.available = true,
    this.reason,
    required this.requested,
    required this.enabled,
    required this.needsSetup,
    required this.setUp,
    required this.canPairDevices,
    required this.connected,
    required this.state,
    required this.addressAssigned,
    required this.checkedAt,
    this.problem,
    this.lastContact,
    this.lastFailure,
    this.testAnswering,
    this.testedAt,
  });

  /// Whether remote access can be managed on this Quark.
  final bool available;

  /// Why remote access is unavailable, such as `multi_instance`.
  final String? reason;

  /// Whether an admin turned remote access on, set up or not.
  final bool requested;

  /// The switch Settings shows: [requested] and [setUp].
  final bool enabled;

  /// [requested] without [setUp] (#3611).
  final bool needsSetup;

  /// Whether setup enrolled the Quark.
  final bool setUp;

  /// Whether phones can be given a key to join.
  final bool canPairDevices;

  /// Whether the Quark's node is connected now.
  final bool connected;

  /// What the node is doing.
  final QuarkNodeState state;

  /// The last failure's kind: `couldNotGetKey`, `couldNotStart`,
  /// `keyRejected`, `serviceUnreachable`, `needsReconnect` or `unknown`, or
  /// null.
  final String? problem;

  /// Whether the node has a remote address.
  final bool addressAssigned;

  /// When the node was last seen connected.
  final DateTime? lastContact;

  /// When the node last failed.
  final DateTime? lastFailure;

  /// Whether the Quark answered on its remote address, or null when no test
  /// was asked for.
  final bool? testAnswering;

  /// When the test ran.
  final DateTime? testedAt;

  /// When the Quark read this.
  final DateTime checkedAt;

  /// Parses the endpoint's JSON.
  factory RemoteAccessDiagnostics.fromJson(Map<String, dynamic> json) {
    DateTime? time(Object? value) =>
        value is String ? DateTime.tryParse(value) : null;
    final test = json['test'];
    final problem = json['problem'] as String?;
    return RemoteAccessDiagnostics(
      available: json['available'] as bool? ?? true,
      reason: json['reason'] as String?,
      requested: json['requested'] as bool? ?? false,
      enabled: json['enabled'] as bool? ?? false,
      needsSetup: json['needsSetup'] as bool? ?? false,
      setUp: json['setUp'] as bool? ?? false,
      canPairDevices: json['canPairDevices'] as bool? ?? false,
      connected: json['connected'] as bool? ?? false,
      state: QuarkNodeState.parse(json['state'] as String?),
      problem: problem == null || problem.isEmpty ? null : problem,
      addressAssigned: json['addressAssigned'] as bool? ?? false,
      lastContact: time(json['lastContact']),
      lastFailure: time(json['lastFailure']),
      testAnswering: test is Map ? test['answering'] as bool? : null,
      testedAt: test is Map ? time(test['at']) : null,
      checkedAt: time(json['checkedAt']) ?? DateTime.now(),
    );
  }
}

/// What `POST /api/v1/settings/remote-access/devices` returns so a phone can
/// join this Quark's tailnet (#2359, #1881).
class PairedDevice {
  /// A single-use pre-auth key in the Quark's household.
  final String authKey;

  /// The coordination server the phone registers with.
  final String controlUrl;

  /// The Quark's own URL on the tailnet, which the phone's proxy dials.
  final String quarkAddress;

  /// Creates a pairing result.
  const PairedDevice({
    required this.authKey,
    required this.controlUrl,
    required this.quarkAddress,
  });

  /// Parses the pairing response. A missing field throws [FormatException];
  /// that text is for a log, and the caller does not show it.
  factory PairedDevice.fromJson(Map<String, dynamic> json) {
    final authKey = json['authKey'] as String? ?? '';
    final controlUrl = json['controlUrl'] as String? ?? '';
    final quarkAddress = json['quarkAddress'] as String? ?? '';
    if (authKey.isEmpty || controlUrl.isEmpty || quarkAddress.isEmpty) {
      throw const FormatException('pairing response is missing a field');
    }
    return PairedDevice(
      authKey: authKey,
      controlUrl: controlUrl,
      quarkAddress: quarkAddress,
    );
  }
}

/// Exact DNS CNAME record an admin creates at their DNS provider (#1558).
class CustomDomainRecord {
  /// Creates a CNAME record description.
  const CustomDomainRecord({
    required this.type,
    required this.name,
    required this.target,
  });

  /// Record type (`CNAME`).
  final String type;

  /// Custom subdomain name.
  final String name;

  /// Target MagicDNS hostname on the tailnet.
  final String target;

  /// Parses the record object from JSON.
  factory CustomDomainRecord.fromJson(Map<String, dynamic> json) =>
      CustomDomainRecord(
        type: json['type'] as String? ?? 'CNAME',
        name: json['name'] as String? ?? '',
        target: json['target'] as String? ?? '',
      );
}

/// Configured custom subdomain, expected MagicDNS target, and live DNS
/// verification result returned by `/api/v1/settings/custom-domain` (#1558).
class CustomDomainStatus {
  /// Creates a custom domain status snapshot.
  const CustomDomainStatus({
    required this.domain,
    required this.configured,
    required this.verified,
    required this.status,
    this.cnameTarget,
    this.resolvedTarget,
    this.error,
    this.record,
  });

  /// Configured custom subdomain, or empty when unset.
  final String domain;

  /// Quark's MagicDNS hostname when remote access is connected.
  final String? cnameTarget;

  /// Whether a custom domain has been saved.
  final bool configured;

  /// Whether live CNAME resolution currently matches [cnameTarget].
  final bool verified;

  /// Normalized CNAME target returned by DNS, when resolved.
  final String? resolvedTarget;

  /// Live verification state.
  final CustomDomainVerificationStatus status;

  /// Short diagnostic from the live DNS check, when verification did not pass.
  final String? error;

  /// Exact CNAME record instructions when both [domain] and [cnameTarget] are
  /// known.
  final CustomDomainRecord? record;

  /// Parses the endpoint's JSON response.
  factory CustomDomainStatus.fromJson(Map<String, dynamic> json) {
    String? nonEmpty(Object? v) => v is String && v.isNotEmpty ? v : null;
    final recordRaw = json['record'];
    return CustomDomainStatus(
      domain: json['domain'] as String? ?? '',
      cnameTarget: nonEmpty(json['cnameTarget']),
      configured: json['configured'] as bool? ?? false,
      verified: json['verified'] as bool? ?? false,
      resolvedTarget: nonEmpty(json['resolvedTarget']),
      status: CustomDomainVerificationStatus.parse(json['status'] as String?),
      error: nonEmpty(json['error']),
      record: recordRaw is Map<String, dynamic>
          ? CustomDomainRecord.fromJson(recordRaw)
          : null,
    );
  }
}

/// Calls `/api/v1/settings/remote-access` and `/api/v1/settings/custom-domain`
/// to read and manage remote access and custom domains.
class RemoteAccessService with AuthenticatedService {
  static final RemoteAccessService instance = RemoteAccessService._();
  RemoteAccessService._();

  /// api: GET /api/v1/settings/remote-access
  static Future<RemoteAccessStatus> getStatus() async {
    final uri = apiBaseUri.resolve('$apiBasePath/settings/remote-access');
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        'Failed to get remote access status',
      );
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return RemoteAccessStatus.fromJson(json);
  }

  /// Reads the Quark's remote access in detail; with [test], the Quark also
  /// checks that it answers on its remote address, which takes up to five
  /// seconds. Admin only.
  ///
  /// api: GET /api/v1/settings/remote-access/diagnostics
  static Future<RemoteAccessDiagnostics> getDiagnostics({
    bool test = false,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/settings/remote-access/diagnostics${test ? '?test=true' : ''}',
    );
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, 'Failed to get remote access diagnostics');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return RemoteAccessDiagnostics.fromJson(json);
  }

  /// Asks the Quark, over the home network, for a key this phone can join with.
  ///
  /// api: POST /api/v1/settings/remote-access/devices
  static Future<PairedDevice> pairDevice() async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/settings/remote-access/devices',
    );
    final response = await instance.authenticatedPost(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      // The status is the whole signal: 409 and 503 are retried, and every
      // other code is shown through Errors. The body is a log, not copy.
      throw ApiException(response.statusCode, 'Failed to pair this device');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return PairedDevice.fromJson(json);
  }

  /// api: POST /api/v1/settings/remote-access
  static Future<RemoteAccessStatus> enable() async {
    final uri = apiBaseUri.resolve('$apiBasePath/settings/remote-access');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{}),
    );
    throwUnlessOk(response, 'Failed to enable remote access');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return RemoteAccessStatus.fromJson(json);
  }

  /// Moves the Quark to another connection service and turns remote access on
  /// there (#5656). Every phone pairs again. Admin only.
  ///
  /// [authKey] joins with a key the service's owner made; the Quark hands it
  /// on and never stores it. The error text is a diagnostic, so it stays in
  /// the log: `Errors.connectionService` words the status.
  ///
  /// api: PUT /api/v1/settings/remote-access/config
  static Future<RemoteAccessStatus> configure({
    required RemoteAccessMode mode,
    String? controlUrl,
    String? provisioningUrl,
    String? authKey,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/settings/remote-access/config',
    );
    final response = await instance.authenticatedPut(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'mode': mode.wire,
        'controlUrl': ?controlUrl,
        'provisioningUrl': ?provisioningUrl,
        'authKey': ?authKey,
      }),
    );
    throwUnlessOk(
      response,
      'Failed to switch the connection service',
      serverText: false,
    );
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return RemoteAccessStatus.fromJson(json);
  }

  /// Whether the connection service at [controlUrl] answers this device at
  /// all, so the app can tell a service that is gone from a Quark that is
  /// switched off (#5660). Sends nothing about the user or the Quark. A
  /// gateway error means whatever is in front of the service is all that is
  /// left of it.
  ///
  /// api: none
  static Future<bool> isServiceReachable(String controlUrl) async {
    final base = controlUrl.replaceFirst(RegExp(r'/+$'), '');
    try {
      final response = await http
          .get(Uri.parse('$base/health'))
          .timeout(ConnectionConfig.remoteProbeTimeout);
      return response.statusCode < 500;
    } catch (_) {
      return false;
    }
  }

  /// api: DELETE /api/v1/settings/remote-access
  static Future<RemoteAccessStatus> disable() async {
    final uri = apiBaseUri.resolve('$apiBasePath/settings/remote-access');
    final response = await instance.authenticatedDelete(uri);
    throwUnlessOk(response, 'Failed to disable remote access');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return RemoteAccessStatus.fromJson(json);
  }

  /// Reads the configured custom domain and checks live DNS CNAME propagation.
  /// Admin only (#1558).
  ///
  /// api: GET /api/v1/settings/custom-domain
  static Future<CustomDomainStatus> getCustomDomain() async {
    final uri = apiBaseUri.resolve('$apiBasePath/settings/custom-domain');
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, 'Failed to get custom domain', serverText: false);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return CustomDomainStatus.fromJson(json);
  }

  /// Validates and saves [domain] as the custom remote-access subdomain,
  /// returning updated DNS setup instructions and verification status. Admin
  /// only (#1558).
  ///
  /// api: PUT /api/v1/settings/custom-domain
  static Future<CustomDomainStatus> setCustomDomain(String domain) async {
    final uri = apiBaseUri.resolve('$apiBasePath/settings/custom-domain');
    final response = await instance.authenticatedPut(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'domain': domain}),
    );
    throwUnlessOk(
      response,
      'Failed to save custom domain',
      clientErrorsOnly: true,
    );
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return CustomDomainStatus.fromJson(json);
  }

  /// Clears any configured custom remote-access subdomain. Admin only (#1558).
  ///
  /// api: DELETE /api/v1/settings/custom-domain
  static Future<CustomDomainStatus> clearCustomDomain() async {
    final uri = apiBaseUri.resolve('$apiBasePath/settings/custom-domain');
    final response = await instance.authenticatedDelete(uri);
    throwUnlessOk(response, 'Failed to clear custom domain', serverText: false);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return CustomDomainStatus.fromJson(json);
  }
}
