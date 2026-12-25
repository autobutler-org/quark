import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/remote_access_measure_controller.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The connection check, folded under "Connection speed" below the
/// remote access details on Settings › This device (#4469): the person says
/// which network the device is on, runs the check, and reads how it reached
/// the Quark, how quickly the Quark answered and how fast it sent, with the
/// last result kept per network and Copy results for support. Opening it
/// reads the saved results.
///
/// Keys: `remote_access_measure_card` on the fold, and those of
/// [RemoteAccessMeasurePanel].
class RemoteAccessMeasureCard extends StatefulWidget {
  /// Creates the card. A test passes its own [controller]; otherwise the
  /// card makes one over the real services and disposes it.
  const RemoteAccessMeasureCard({
    required this.appVersion,
    this.controller,
    super.key,
  });

  /// This app's version, for the copied results.
  final String appVersion;

  /// The controller the card reads and runs the check through.
  final RemoteAccessMeasureController? controller;

  @override
  State<RemoteAccessMeasureCard> createState() =>
      _RemoteAccessMeasureCardState();
}

class _RemoteAccessMeasureCardState extends State<RemoteAccessMeasureCard> {
  late final RemoteAccessMeasureController _controller =
      widget.controller ?? RemoteAccessMeasureController();
  bool _loaded = false;

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _copy() {
    final report = _controller.report(
      appVersion: widget.appVersion,
      platform: reportPlatform(),
    );
    if (report == null) return;
    unawaited(copyToClipboard(context, report, message: 'Results copied'));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => ExpansionTile(
        key: const ValueKey('remote_access_measure_card'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        expandedAlignment: Alignment.centerLeft,
        title: const Text('Connection speed'),
        subtitle: const Text('See how fast this device reaches your Quark'),
        onExpansionChanged: (open) {
          if (!open || _loaded) return;
          _loaded = true;
          unawaited(_controller.load());
        },
        children: [
          RemoteAccessMeasurePanel(
            networks: _controller.networks,
            selectedNetworkId: _controller.network.id,
            onNetworkSelected: _controller.selectNetwork,
            readings: _controller.readings,
            isMeasuring: _controller.isMeasuring,
            progress: _controller.progress,
            error: _controller.error,
            onMeasure: () => unawaited(_controller.measure()),
            onCopyReport: _copy,
            copyUnavailableReason: clipboardUnavailableReason,
          ),
        ],
      ),
    );
  }
}
