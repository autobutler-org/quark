/// The connection check in words (#4469): [measureReading] for the person
/// looking at Settings, with no networking terms in it, and
/// [measureReportLines] for the report they copy to support, which keeps the
/// numbers and the terms.
library;

import 'package:quark/utils/remote_access_diagnostics.dart';
import 'package:quark/utils/remote_access_measure.dart';
import 'package:quark/utils/remote_access_measure_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef _Config = RemoteAccessMeasureConfig;

/// How [route] reads as a headline.
String measureRouteWords(MeasureRoute route) => switch (route) {
  MeasureRoute.home => 'On your home network',
  MeasureRoute.direct => 'Straight to your Quark',
  MeasureRoute.relayed => 'Through a helper server',
  MeasureRoute.unknown => 'Through remote access',
};

/// How long the Quark took to answer, in a sentence.
String measureAnswerWords(double ms) {
  final shown = '${ms.round()} ms';
  if (ms < _Config.quickAnswerMs) return 'Answers quickly ($shown).';
  if (ms < _Config.slowAnswerMs) return 'Answers a little slowly ($shown).';
  return 'Slow to answer ($shown).';
}

/// How fast the Quark sent, in a sentence. Null [mbps] means the download
/// could not be timed.
String measureSpeedWords(double? mbps) {
  if (mbps == null) return "The speed couldn't be worked out.";
  final shown = mbps < 10 ? mbps.toStringAsFixed(1) : mbps.round().toString();
  final verdict = mbps < _Config.slowMbps
      ? 'Slow: photos will take a while to open.'
      : mbps < _Config.videoMbps
      ? 'Fine for photos and music.'
      : mbps < _Config.fastMbps
      ? 'Good for photos, music and most video.'
      : 'Fast: good for everything, video included.';
  return 'About $shown Mbps. $verdict';
}

/// What a person should know about [route], or null when there is nothing
/// to add.
String? measureRouteNote(MeasureRoute route) => switch (route) {
  MeasureRoute.relayed =>
    "This device couldn't reach your Quark directly on this network, so "
        'everything takes a detour. That is normal on some mobile and '
        'public networks.',
  _ => null,
};

/// [m] as the panel shows it.
RemoteAccessMeasureReading measureReading(RemoteAccessMeasurement m) {
  final mbps = m.mbps;
  final slow =
      mbps == null ||
      mbps < _Config.slowMbps ||
      m.latencyMs >= _Config.slowAnswerMs;
  return RemoteAccessMeasureReading(
    id: m.network.id,
    network: m.network.label,
    headline: measureRouteWords(m.route),
    measured: diagnosticTime(m.at, never: ''),
    details: [
      measureAnswerWords(m.latencyMs),
      measureSpeedWords(mbps),
      ?measureRouteNote(m.route),
    ],
    tone: slow || m.route == MeasureRoute.relayed
        ? RemoteAccessDiagnosticTone.warning
        : RemoteAccessDiagnosticTone.good,
  );
}

/// [results] as report lines, one per network, in the terms the measurement
/// plan uses: the path before and after the download, the tunnel and TCP
/// round trips, the download, and both network checks.
List<RemoteAccessDiagnostic> measureReportLines(
  List<RemoteAccessMeasurement> results,
) => [
  for (final m in results)
    RemoteAccessDiagnostic(
      id: m.network.id,
      label: m.network.label,
      value: [
        'checked ${diagnosticTime(m.at, never: 'unknown')}',
        'path ${_pathWords(m)}',
        if (m.tunnelAvgMs case final avg?)
          'tunnel RTT min ${_ms(m.tunnelMinMs ?? avg)} avg ${_ms(avg)}',
        if (m.tcpAvgMs case final tcp?) 'TCP RTT ${_ms(tcp)}',
        'answer ${_ms(m.answerMs)}',
        '${(m.bytes / (1024 * 1024)).toStringAsFixed(1)} MB in '
            '${(m.downloadMs / 1000).toStringAsFixed(1)} s'
            '${m.mbps == null ? '' : ' (${m.mbps!.toStringAsFixed(1)} Mbps)'}',
        if (m.deviceNetwork case final device?) 'device network: $device',
        if (m.quarkNetwork case final quark?) 'Quark network: $quark',
      ].join('; '),
    ),
];

String _ms(double ms) => '${ms.toStringAsFixed(1)} ms';

String _pathWords(RemoteAccessMeasurement m) {
  if (m.route == MeasureRoute.home) return 'home network';
  final before = m.pathBefore;
  final after = m.pathAfter;
  if (before == null && after == null) return 'not visible from this device';
  if (before == null || after == null || before == after) {
    return after ?? before!;
  }
  return '$before -> $after';
}
