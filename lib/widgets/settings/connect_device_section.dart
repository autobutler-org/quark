import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connect_device_controller.dart';
import 'package:quark/utils/android_install_urls.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// The Connect a device section of Settings' Network section (#3217): a
/// heading over the [ConnectDevicePanel], fed by a
/// [ConnectDeviceController] and copying through the app's clipboard.
///
/// The QR code holds the Quark's `quark://app/connect` link, so a phone's
/// camera opens it in the Quark app (#6091). **Get it here**, under the code,
/// opens the page the Quark app is downloaded from, for a phone without it.
///
/// It takes no space on a Quark too old to say how to connect. When it shows
/// it ends with its own gap, so a parent needs no spacing that would be left
/// behind when it does not.
///
/// Key: `connect_device_section`, on the section while it shows.
class ConnectDeviceSection extends StatefulWidget {
  /// Creates the section, with the real service unless [controller] is
  /// given.
  const ConnectDeviceSection({
    this.controller,
    this.openUrl = _launchExternally,
    super.key,
  });

  /// Injected for tests. Created and disposed here when null.
  final ConnectDeviceController? controller;

  /// Opens a web address outside the app, true when it did. Injected for
  /// tests.
  final Future<bool> Function(Uri url) openUrl;

  static Future<bool> _launchExternally(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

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

  Future<void> _getApp() async {
    const action = 'open the download page';
    try {
      final opened = await widget.openUrl(
        Uri.parse(AndroidInstallUrls.githubLatestRelease),
      );
      if (!opened && mounted) {
        showMessage(
          context,
          Errors.message(Exception('launchUrl returned false'), action),
        );
      }
    } catch (error) {
      if (mounted) showMessage(context, Errors.message(error, action));
    }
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
                      appLink: info.appLink,
                    ),
              isLoading: _controller.isLoading && info == null,
              error: error == null
                  ? null
                  : Errors.message(error, 'load how to connect to your Quark'),
              onRetry: _controller.load,
              onCopy: (text) => copyToClipboard(context, text),
              copyUnavailableReason: clipboardUnavailableReason,
              onGetApp: _getApp,
            ),
          ),
        );
      },
    );
  }
}
