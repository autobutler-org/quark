/// Turns the bridge's peer status into debug log lines (#3883).
///
/// The bridge keeps the upstream's latest path changes and request timings. A
/// debug build reads them every so often; [TunnelPathLog] remembers what it
/// has already logged and returns only what is new, so each change and each
/// request is logged once. [TunnelPathLog.summary] is the one line a person
/// measuring a network copies down: path, round-trip times, and the phone's
/// NAT.
library;

/// Remembers the newest path change and request already logged.
class TunnelPathLog {
  DateTime? _lastChange;
  DateTime? _lastRequest;

  /// Forgets what was logged, for a node that just started.
  void reset() {
    _lastChange = null;
    _lastRequest = null;
  }

  /// The lines for whatever in [peerStatus] is newer than the last call.
  ///
  /// [peerStatus] is the JSON `EmbeddedTunnel.peerStatus` returns. A path
  /// change reads `path: relay (nyc) at <time>`; a request reads
  /// `request files 200: headers 120.0 ms, body 340.5 ms, 12345 bytes`.
  List<String> lines(Map<String, dynamic> peerStatus) {
    final lines = <String>[];
    for (final change in _entries(peerStatus['pathChanges'])) {
      final at = DateTime.tryParse(change['at'] as String? ?? '');
      if (at == null || !_isNew(at, _lastChange)) continue;
      _lastChange = at;
      lines.add('path: ${change['path']} at ${at.toIso8601String()}');
    }
    for (final request in _entries(peerStatus['requests'])) {
      final at = DateTime.tryParse(request['at'] as String? ?? '');
      if (at == null || !_isNew(at, _lastRequest)) continue;
      _lastRequest = at;
      lines.add(
        'request ${request['route']} ${request['status']}: '
        'headers ${request['headersMs']} ms, body ${request['bodyMs']} ms, '
        '${request['bytes']} bytes',
      );
    }
    return lines;
  }

  /// One line with everything the #3883 matrix asks of the phone:
  ///
  /// ```text
  /// summary: path relay (nyc); tunnel ping 3/3 min 41.2 avg 44.0 ms via relay (nyc); tcp ping 3/3 min 43.0 avg 47.5 ms; nat udp=true mapping-varies-by-destination=no upnp=no nat-pmp=no pcp=no; relay latency 18.2 ms
  /// ```
  ///
  /// [peerStatus] and [ping] are the JSON `EmbeddedTunnel.peerStatus` and
  /// `EmbeddedTunnel.ping` return. The bridge's own error text is left out:
  /// a ping that got no answer reads `no answer`.
  static String summary(
    Map<String, dynamic> peerStatus,
    Map<String, dynamic> ping,
  ) {
    final parts = <String>[
      'path ${_path(peerStatus['upstream'])}',
      'tunnel ping ${_ping(ping['tunnel'], withPath: true)}',
      'tcp ping ${_ping(ping['tcp'])}',
    ];
    final network = peerStatus['network'];
    if (network is Map<String, dynamic>) {
      parts.add(
        'nat udp=${network['udp']} '
        'mapping-varies-by-destination='
        '${network['mappingVariesByDestination']} '
        'upnp=${network['upnp']} nat-pmp=${network['natpmp']} '
        'pcp=${network['pcp']}',
      );
      final latency = network['preferredRelayLatencyMs'];
      if (latency is num && latency > 0) {
        parts.add('relay latency $latency ms');
      }
    } else {
      parts.add('nat unknown');
    }
    return 'summary: ${parts.join('; ')}';
  }

  /// `direct (internet)`, `relay (nyc)`, `idle`, or `unknown` without a peer.
  static String _path(Object? upstream) {
    if (upstream is! Map<String, dynamic>) return 'unknown';
    final path = upstream['path'] as String? ?? 'unknown';
    final detail = switch (path) {
      'direct' => upstream['network'],
      'relay' => upstream['relayRegion'],
      _ => null,
    };
    return detail is String && detail.isNotEmpty ? '$path ($detail)' : path;
  }

  /// `3/3 min 41.2 avg 44.0 ms`, with `via <path>` when [withPath] is set.
  static String _ping(Object? stats, {bool withPath = false}) {
    if (stats is! Map<String, dynamic>) return 'no node';
    final sent = stats['sent'] ?? 0;
    final received = stats['received'] ?? 0;
    if (received is! num || received == 0) return '0/$sent no answer';
    final via = stats['path'];
    return '$received/$sent min ${stats['minMs']} avg ${stats['avgMs']} ms'
        '${withPath && via is String && via.isNotEmpty ? ' via $via' : ''}';
  }

  static bool _isNew(DateTime at, DateTime? last) =>
      last == null || at.isAfter(last);

  static Iterable<Map<String, dynamic>> _entries(Object? list) =>
      list is List ? list.whereType<Map<String, dynamic>>() : const [];
}
