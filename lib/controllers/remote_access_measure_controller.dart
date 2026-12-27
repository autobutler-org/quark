import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/services/app_tunnel.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/remote_access_measure_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_measure.dart';
import 'package:quark/utils/remote_access_measure_config.dart';
import 'package:quark/utils/remote_access_measure_text.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

/// What a running connection check is doing.
enum MeasureStage {
  /// Timing how quickly the Quark answers.
  answering,

  /// Asking the device's remote access node which route it is using.
  routing,

  /// Timing the download.
  downloading,
}

/// The connection check on Settings › This device (#4469): the person picks
/// the kind of network the device is on, and the check records the route to
/// the Quark (home network, direct, or through a relay), how quickly the
/// Quark answers and how fast it sends, keeping the last result per network.
///
/// Every call arrives as a function parameter defaulting to the real one, so
/// a test passes fakes without a mocking library.
class RemoteAccessMeasureController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  RemoteAccessMeasureController({
    Future<MeasureDownload> Function({int bytes}) timeDownload =
        _defaultTimeDownload,
    Future<Map<String, dynamic>> Function() peerStatus = _defaultPeerStatus,
    Future<Map<String, dynamic>> Function({int count}) ping = _defaultPing,
    Future<String?> Function() quarkNetworkCheck =
        RemoteAccessMeasureService.quarkNetworkCheck,
    Future<List<RemoteAccessMeasurement>> Function() loadSaved =
        RemoteAccessMeasureService.loadSaved,
    Future<void> Function(List<RemoteAccessMeasurement>) save =
        RemoteAccessMeasureService.save,
    ConnectionMode? Function() mode = _defaultMode,
    bool Function() hasNode = _defaultHasNode,
    bool Function() isAdmin = _defaultIsAdmin,
    DateTime Function() now = DateTime.now,
  }) : _timeDownload = timeDownload,
       _peerStatus = peerStatus,
       _ping = ping,
       _quarkNetworkCheck = quarkNetworkCheck,
       _loadSaved = loadSaved,
       _save = save,
       _mode = mode,
       _hasNode = hasNode,
       _isAdmin = isAdmin,
       _now = now;

  final Future<MeasureDownload> Function({int bytes}) _timeDownload;
  final Future<Map<String, dynamic>> Function() _peerStatus;
  final Future<Map<String, dynamic>> Function({int count}) _ping;
  final Future<String?> Function() _quarkNetworkCheck;
  final Future<List<RemoteAccessMeasurement>> Function() _loadSaved;
  final Future<void> Function(List<RemoteAccessMeasurement>) _save;
  final ConnectionMode? Function() _mode;
  final bool Function() _hasNode;
  final bool Function() _isAdmin;
  final DateTime Function() _now;

  static Future<MeasureDownload> _defaultTimeDownload({
    int bytes = RemoteAccessMeasureConfig.downloadBytes,
  }) => RemoteAccessMeasureService.timeDownload(bytes: bytes);
  static Future<Map<String, dynamic>> _defaultPeerStatus() =>
      appTunnel.peerStatus();
  static Future<Map<String, dynamic>> _defaultPing({int count = 5}) =>
      appTunnel.ping(count: count);
  static ConnectionMode? _defaultMode() => ConnectionController.instance.mode;
  static bool _defaultHasNode() => EmbeddedTunnel.runsOnDeviceNode;
  static bool _defaultIsAdmin() => AppSettings.instance.isAdmin.value;

  List<RemoteAccessMeasurement> _results = const [];
  MeasureNetwork? _chosen;
  MeasureStage? _stage;
  String? _error;

  /// The last measurement for each network checked so far, in the order of
  /// [MeasureNetwork].
  List<RemoteAccessMeasurement> get results => _results;

  /// [results] in plain words, for the panel.
  List<RemoteAccessMeasureReading> get readings => [
    for (final result in _results) measureReading(result),
  ];

  /// The networks to choose between, for the panel.
  List<RemoteAccessMeasureNetwork> get networks => [
    for (final network in MeasureNetwork.values)
      RemoteAccessMeasureNetwork(id: network.id, label: network.label),
  ];

  /// The network the next check is filed under: the person's choice, or
  /// until they make one, home Wi-Fi on the home network and other Wi-Fi
  /// away from it.
  MeasureNetwork get network =>
      _chosen ??
      (_mode() == ConnectionMode.local
          ? MeasureNetwork.homeWifi
          : MeasureNetwork.otherWifi);

  /// Whether a check is running.
  bool get isMeasuring => _stage != null;

  /// What the running check is doing, or null when none is.
  MeasureStage? get stage => _stage;

  /// [stage] in words for the panel.
  String? get progress => switch (_stage) {
    null => null,
    MeasureStage.answering => 'Seeing how quickly your Quark answers…',
    MeasureStage.routing => 'Finding the route to your Quark…',
    MeasureStage.downloading => 'Timing a download…',
  };

  /// Why the last check failed, from [Errors], or null.
  String? get error => _error;

  /// Reads the measurements saved on this device.
  Future<void> load() async {
    try {
      _results = _sorted(await _loadSaved());
    } catch (error) {
      debugPrint('[remote_access_measure_controller.dart] load: $error');
    }
    notifyListeners();
  }

  /// Files the next check under the network saved as [id].
  void selectNetwork(String id) {
    final network = MeasureNetwork.parse(id);
    if (network == null || isMeasuring) return;
    _chosen = network;
    notifyListeners();
  }

  /// Runs a check on [network] and keeps its result in place of the last
  /// one for that network.
  Future<void> measure() async {
    if (isMeasuring) return;
    final network = this.network;
    final mode = _mode();
    final remote = mode == ConnectionMode.remote && _hasNode();
    _error = null;
    _setStage(MeasureStage.answering);
    // The Quark's own check runs beside everything else. It is a detail for
    // the report, so a failure or a slow answer only leaves it out.
    final quarkNetwork = _isAdmin()
        ? _optional(
            () => _quarkNetworkCheck().timeout(
              RemoteAccessMeasureConfig.quarkNetworkTimeout,
            ),
          )
        : Future<String?>.value();
    try {
      var answerMs = double.infinity;
      for (var i = 0; i < RemoteAccessMeasureConfig.answerTries; i++) {
        final answer = await _timeDownload(bytes: 1);
        answerMs = math.min(answerMs, _millis(answer.toHeaders));
      }

      Map<String, dynamic>? before;
      Map<String, dynamic>? pings;
      if (remote) {
        _setStage(MeasureStage.routing);
        before = await _optional(_peerStatus);
        pings = await _optional(
          () => _ping(count: RemoteAccessMeasureConfig.pingCount),
        );
      }

      _setStage(MeasureStage.downloading);
      final download = await _timeDownload(
        bytes: RemoteAccessMeasureConfig.downloadBytes,
      );
      // Read the path again: traffic is what moves a connection off a relay.
      final after = remote ? await _optional(_peerStatus) : null;

      final tunnel = pings?['tunnel'] as Map<String, dynamic>?;
      final tcp = pings?['tcp'] as Map<String, dynamic>?;
      final pathBefore = describeMeasurePath(
        before?['upstream'] as Map<String, dynamic>?,
      );
      final pathAfter = describeMeasurePath(
        after?['upstream'] as Map<String, dynamic>?,
      );
      final measurement = RemoteAccessMeasurement(
        network: network,
        route: measureRoute(
          mode,
          _usable(pathAfter) ?? _usable(pathBefore) ?? tunnel?['path'],
        ),
        answerMs: answerMs,
        bytes: download.bytes,
        downloadMs: download.body.inMilliseconds,
        at: _now(),
        pathBefore: pathBefore,
        pathAfter: pathAfter,
        tunnelMinMs: _answered(tunnel, 'minMs'),
        tunnelAvgMs: _answered(tunnel, 'avgMs'),
        tcpAvgMs: _answered(tcp, 'avgMs'),
        deviceNetwork: describeNetworkCheck(
          (after ?? before)?['network'] as Map<String, dynamic>?,
        ),
        quarkNetwork: await quarkNetwork,
      );
      _results = _sorted([
        for (final result in _results)
          if (result.network != network) result,
        measurement,
      ]);
      try {
        await _save(_results);
      } catch (error) {
        debugPrint('[remote_access_measure_controller.dart] save: $error');
      }
    } catch (error) {
      debugPrint('[remote_access_measure_controller.dart] $error');
      _error = Errors.message(error, 'check the connection');
    } finally {
      _stage = null;
      notifyListeners();
    }
  }

  /// The results to copy for support, or null before the first check.
  String? report({required String appVersion, required String platform}) {
    if (_results.isEmpty) return null;
    return buildRemoteAccessReport(
      subject: 'connection check',
      diagnostics: measureReportLines(_results),
      appVersion: appVersion,
      quarkVersion: null,
      platform: platform,
      now: _now(),
    );
  }

  void _setStage(MeasureStage stage) {
    _stage = stage;
    notifyListeners();
  }

  static List<RemoteAccessMeasurement> _sorted(
    List<RemoteAccessMeasurement> results,
  ) => [...results]..sort((a, b) => a.network.index - b.network.index);

  static double _millis(Duration d) => d.inMicroseconds / 1000;

  /// A path that says something: not `idle` or `unknown`.
  static String? _usable(String? path) =>
      path == null || path.startsWith('idle') || path.startsWith('unknown')
      ? null
      : path;

  /// [field] of a ping summary, or null when no ping was answered.
  static double? _answered(Map<String, dynamic>? stats, String field) =>
      ((stats?['received'] as num?) ?? 0) > 0
      ? (stats?[field] as num?)?.toDouble()
      : null;

  /// [read]'s answer, or null when it fails: the node's own view is extra,
  /// and the check goes on without it.
  static Future<T?> _optional<T>(Future<T?> Function() read) async {
    try {
      return await read();
    } catch (error) {
      debugPrint('[remote_access_measure_controller.dart] optional: $error');
      return null;
    }
  }
}
