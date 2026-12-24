import 'remote_access_diagnostic.dart';

/// The last connection check on one network, already in plain words (#4469):
/// how the device reached the Quark there, how quickly it answered and how
/// fast it sent.
class RemoteAccessMeasureReading {
  /// Creates the reading for the network named [network].
  const RemoteAccessMeasureReading({
    required this.id,
    required this.network,
    required this.headline,
    required this.measured,
    this.details = const [],
    this.tone = RemoteAccessDiagnosticTone.neutral,
  });

  /// A stable name for the reading, used in its key. The caller uses the
  /// network's id.
  final String id;

  /// The network the check ran on, such as "Mobile data".
  final String network;

  /// How the device reached the Quark, such as "Straight to your Quark".
  final String headline;

  /// When the check ran, such as "2026-12-24 09:41".
  final String measured;

  /// One sentence each on how quickly the Quark answered, how fast it sent,
  /// and anything worth knowing about the route.
  final List<String> details;

  /// How the reading looks at a glance.
  final RemoteAccessDiagnosticTone tone;
}
