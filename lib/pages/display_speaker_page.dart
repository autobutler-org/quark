import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/display_speaker_controller.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings > Maintenance > Display speaker (#5466): pairs the Bluetooth
/// speaker a display kiosk plays music through, from an admin's phone.
///
/// Shows the paired speaker (Connected or Off, its battery, Test sound and
/// Forget), the chime question after a pairing, and the 30-second Find
/// speakers scan with one-tap pairing.
///
/// A drill-down at `/settings/maintenance/display-speaker`, gated to admins
/// by the router. Pull down to refresh.
class DisplaySpeakerPage extends StatefulWidget {
  /// Creates the page over [controller], or the real services when null.
  const DisplaySpeakerPage({this.controller, super.key});

  /// Overrides the controller for tests. Created and disposed here when null.
  final DisplaySpeakerController? controller;

  @override
  State<DisplaySpeakerPage> createState() => _DisplaySpeakerPageState();
}

class _DisplaySpeakerPageState extends State<DisplaySpeakerPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final DisplaySpeakerController _controller =
      widget.controller ?? DisplaySpeakerController();

  @override
  Future<void> refresh() => _controller.load();

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Scaffold(
      key: const ValueKey('display_speaker_page'),
      appBar: const ChromeAppBar(title: Text('Display speaker')),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: manualRefresh,
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) {
              final paired = _controller.pairedSpeaker;
              final chime = _controller.chimeSpeaker;
              final loadError = _controller.loadError;
              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.all(tokens.spacingMd),
                children: [
                  if (_controller.status == null && loadError == null)
                    const Center(child: QuarkLoader()),
                  if (loadError != null)
                    Text(
                      loadError,
                      key: const ValueKey('display_speaker_load_error'),
                      style: TextStyle(color: tokens.error),
                    ),
                  if (_controller.status != null && !_controller.isAvailable)
                    const QuarkInfoNote(
                      key: ValueKey('display_speaker_unavailable'),
                      text:
                          "This Quark has no Bluetooth adapter, so it can't "
                          'play through a speaker.',
                    ),
                  if (_controller.isAvailable) ...[
                    if (chime != null) ...[
                      SpeakerChimePrompt(
                        speakerName: chime.name,
                        isBusy: _controller.isBusy,
                        error: _controller.chimeError,
                        onKeep: _controller.keep,
                        onForget: _controller.notMine,
                        onPlayAgain: _controller.playChimeAgain,
                      ),
                      SizedBox(height: tokens.spacingLg),
                    ],
                    if (paired != null && chime == null) ...[
                      QuarkSection(
                        title: 'Speaker',
                        child: BluetoothSpeakerCard(
                          speaker: paired,
                          isBusy: _controller.isBusy,
                          error: _controller.speakerError,
                          onTestSound: _controller.testSound,
                          onForget: _controller.forgetPaired,
                        ),
                      ),
                      SizedBox(height: tokens.spacingLg),
                    ],
                    QuarkSection(
                      title: paired == null
                          ? 'Find a speaker'
                          : 'Switch to another speaker',
                      child: BluetoothSpeakerScanList(
                        speakers: _controller.foundSpeakers,
                        isScanning: _controller.isScanning,
                        hasScanned: _controller.hasScanned,
                        pairingId: _controller.pairingId,
                        error: _controller.scanError,
                        onFindSpeakers: _controller.findSpeakers,
                        onPair: _controller.pair,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
