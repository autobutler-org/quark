import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connect_device_controller.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Connect a device section of Quark admin's Network tab (#3217): a
/// heading over the [ConnectDevicePanel], fed by a
/// [ConnectDeviceController] and copying through the app's clipboard.
///
/// It takes no space on a Quark too old to say how to connect. When it shows
/// it ends with its own gap, so a parent needs no spacing that would be left
/// behind when it does not.
///
/// Key: `connect_device_section`, on the section while it shows.
class ConnectDeviceSection extends StatefulWidget {
  /// Creates the section, with the real service unless [controller] is
  /// given.
  const ConnectDeviceSection({this.controller, super.key});

  /// Injected for tests. Created and disposed here when null.
  final ConnectDeviceController? controller;

  @override
  State<ConnectDeviceSection> createState() => _ConnectDeviceSectionState();
}

class _ConnectDeviceSectionState extends State<ConnectDeviceSection> {
  late final ConnectDeviceController _controller =
      widget.controller ?? ConnectDeviceController();

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        if (!_controller.isAvailable) return const SizedBox.shrink();
        final info = _controller.info;
        final error = _controller.error;
        return Padding(
          key: const ValueKey('connect_device_section'),
          padding: EdgeInsets.only(bottom: QuarkTokens.of(context).spacingMd),
          child: QuarkSection(
            title: 'Connect a device',
            child: ConnectDevicePanel(
              info: info == null
                  ? null
                  : ConnectDeviceInfo(
                      address: info.homeAddress,
                      fingerprint: info.fingerprint,
                      pairingLink: info.pairingLink,
                    ),
              isLoading: _controller.isLoading && info == null,
              error: error == null
                  ? null
                  : Errors.message(error, 'load how to connect to your Quark'),
              onRetry: _controller.load,
              onCopy: (text) => copyToClipboard(context, text),
              copyUnavailableReason: clipboardUnavailableReason,
            ),
          ),
        );
      },
    );
  }
}
