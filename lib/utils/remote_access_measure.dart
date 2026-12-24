/// What the connection check records (#4469): the kind of network the
/// person said the device is on, the route its traffic took to the Quark,
/// how quickly the Quark answered and how fast it sent.
///
/// A [RemoteAccessMeasurement] holds numbers, a relay's region code and
/// yes/no facts about the network only: no keys, names or addresses.
library;

import 'package:quark_widgets/quark_widgets.dart' show ConnectionMode;

/// The kinds of network the measurement plan compares.
enum MeasureNetwork {
  /// The Wi-Fi the Quark is on: the control.
  homeWifi('home_wifi', 'Home Wi-Fi'),

  /// Someone else's Wi-Fi: a café, an office, a hotel.
  otherWifi('other_wifi', 'Other Wi-Fi'),

  /// The phone's own mobile data.
  mobileData('mobile_data', 'Mobile data'),

  /// Another phone's hotspot.
  hotspot('hotspot', 'Phone hotspot');

  const MeasureNetwork(this.id, this.label);

  /// The name the network is saved and keyed under.
  final String id;

  /// What the person reads.
  final String label;

  /// The network saved as [id], or null for one this app does not know.
  static MeasureNetwork? parse(String? id) {
    for (final network in values) {
      if (network.id == id) return network;
    }
    return null;
  }
}

/// How the device's traffic reached the Quark.
enum MeasureRoute {
  /// Over the home network, with no remote access involved.
  home,

  /// Through remote access, device and Quark talking to each other directly.
  direct,

  /// Through remote access, by way of a relay server in between.
  relayed,

  /// Through remote access, by a route this device cannot see: a browser,
  /// or a desktop without its own node.
  unknown;

  /// The route saved as [name], [unknown] for one this app does not know.
  static MeasureRoute parse(String? name) =>
      values.asNameMap()[name] ?? unknown;
}

/// The route for a device in [mode] whose node reports [path] (`direct`,
/// `relay`, `peer-relay`, `idle`, `unknown`, or a description starting with
/// one of them such as `relay (nyc)`).
MeasureRoute measureRoute(ConnectionMode? mode, String? path) {
  if (mode == ConnectionMode.local) return MeasureRoute.home;
  final kind = (path ?? '').trim();
  if (kind.startsWith('direct')) return MeasureRoute.direct;
  if (kind.startsWith('relay') || kind.startsWith('peer-relay')) {
    return MeasureRoute.relayed;
  }
  return MeasureRoute.unknown;
}

/// A node's path in a few words, as its own log writes it: `direct (lan)`,
/// `relay (nyc)`. Null when [peer] is null or names no path.
String? describeMeasurePath(Map<String, dynamic>? peer) {
  final path = peer?['path'] as String?;
  if (path == null || path.isEmpty) return null;
  final network = peer?['network'] as String? ?? '';
  final region = peer?['relayRegion'] as String? ?? '';
  if (path == 'direct' && network.isNotEmpty) return '$path ($network)';
  if (path == 'relay' && region.isNotEmpty) return '$path ($region)';
  return path;
}

/// A network check (the device's or the Quark's) in a few words: whether UDP
/// gets out, whether the NAT changes its mapping per destination, which
/// router port mapping protocols answered, and the nearest relay's latency.
/// Null when [check] is null.
String? describeNetworkCheck(Map<String, dynamic>? check) {
  if (check == null) return null;
  String yesNo(Object? value) => value is String && value.isNotEmpty
      ? value
      : value is bool
      ? (value ? 'yes' : 'no')
      : 'unknown';
  final relay = check['preferredRelay'] as String? ?? '';
  final latency = (check['preferredRelayLatencyMs'] as num?)?.toDouble();
  return [
    'UDP ${yesNo(check['udp'])}',
    'NAT varies by destination ${yesNo(check['mappingVariesByDestination'])}',
    'UPnP ${yesNo(check['upnp'])}',
    'NAT-PMP ${yesNo(check['natpmp'])}',
    'PCP ${yesNo(check['pcp'])}',
    if (relay.isNotEmpty) 'nearest relay $relay',
    if (latency != null && latency > 0)
      'relay latency ${latency.toStringAsFixed(1)} ms',
  ].join(', ');
}

/// One timed download: how long the Quark took to start answering, and how
/// many bytes arrived in how long after that.
class MeasureDownload {
  /// Creates a timing.
  const MeasureDownload({
    required this.bytes,
    required this.toHeaders,
    required this.body,
  });

  /// How many bytes of the body arrived.
  final int bytes;

  /// From sending the request to the response headers.
  final Duration toHeaders;

  /// From the response headers to the last byte counted.
  final Duration body;
}

/// One connection check on one network.
class RemoteAccessMeasurement {
  /// Creates a measurement.
  const RemoteAccessMeasurement({
    required this.network,
    required this.route,
    required this.answerMs,
    required this.bytes,
    required this.downloadMs,
    required this.at,
    this.pathBefore,
    this.pathAfter,
    this.tunnelMinMs,
    this.tunnelAvgMs,
    this.tcpAvgMs,
    this.deviceNetwork,
    this.quarkNetwork,
  });

  /// Reads a saved measurement, or null when [json] is not one this app
  /// wrote.
  static RemoteAccessMeasurement? fromJson(Map<String, dynamic> json) {
    final network = MeasureNetwork.parse(json['network'] as String?);
    final at = DateTime.tryParse(json['at'] as String? ?? '');
    final answerMs = (json['answerMs'] as num?)?.toDouble();
    final bytes = (json['bytes'] as num?)?.toInt();
    final downloadMs = (json['downloadMs'] as num?)?.toInt();
    if (network == null ||
        at == null ||
        answerMs == null ||
        bytes == null ||
        downloadMs == null) {
      return null;
    }
    return RemoteAccessMeasurement(
      network: network,
      route: MeasureRoute.parse(json['route'] as String?),
      answerMs: answerMs,
      bytes: bytes,
      downloadMs: downloadMs,
      at: at,
      pathBefore: json['pathBefore'] as String?,
      pathAfter: json['pathAfter'] as String?,
      tunnelMinMs: (json['tunnelMinMs'] as num?)?.toDouble(),
      tunnelAvgMs: (json['tunnelAvgMs'] as num?)?.toDouble(),
      tcpAvgMs: (json['tcpAvgMs'] as num?)?.toDouble(),
      deviceNetwork: json['deviceNetwork'] as String?,
      quarkNetwork: json['quarkNetwork'] as String?,
    );
  }

  /// The network the person said the device was on.
  final MeasureNetwork network;

  /// How the traffic reached the Quark once the download had run.
  final MeasureRoute route;

  /// The quickest of the tiny requests, from sending to the Quark's answer,
  /// in milliseconds.
  final double answerMs;

  /// How many bytes the timed download received.
  final int bytes;

  /// How long those bytes took, in milliseconds.
  final int downloadMs;

  /// When the check finished.
  final DateTime at;

  /// The node's path before the download, such as `relay (nyc)`. Null on the
  /// home network and where the device has no node.
  final String? pathBefore;

  /// The node's path after the download, which a direct connection has often
  /// replaced a relay by.
  final String? pathAfter;

  /// The quickest ping inside the tunnel, in milliseconds.
  final double? tunnelMinMs;

  /// The average ping inside the tunnel, in milliseconds.
  final double? tunnelAvgMs;

  /// The average time to open a TCP connection through the tunnel, in
  /// milliseconds.
  final double? tcpAvgMs;

  /// The device's own network check, from [describeNetworkCheck].
  final String? deviceNetwork;

  /// The Quark's network check, from [describeNetworkCheck]. Admins only.
  final String? quarkNetwork;

  /// How long the Quark takes to answer: the tunnel's average ping where
  /// there is one, the quickest tiny request otherwise.
  double get latencyMs => tunnelAvgMs ?? answerMs;

  /// The download's speed in megabits a second, or null when nothing was
  /// timed.
  double? get mbps =>
      bytes <= 0 || downloadMs <= 0 ? null : bytes * 8 / downloadMs / 1000;

  /// The measurement as it is saved on the device.
  Map<String, dynamic> toJson() => {
    'network': network.id,
    'route': route.name,
    'answerMs': answerMs,
    'bytes': bytes,
    'downloadMs': downloadMs,
    'at': at.toUtc().toIso8601String(),
    'pathBefore': ?pathBefore,
    'pathAfter': ?pathAfter,
    'tunnelMinMs': ?tunnelMinMs,
    'tunnelAvgMs': ?tunnelAvgMs,
    'tcpAvgMs': ?tcpAvgMs,
    'deviceNetwork': ?deviceNetwork,
    'quarkNetwork': ?quarkNetwork,
  };
}
