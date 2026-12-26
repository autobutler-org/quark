import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/device_app_setup_config.dart';
import 'package:quark/controllers/network_drive_controller.dart';
import 'package:quark/controllers/opds_setup_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/settings/opds_setup_section.dart';
import 'package:quark/widgets/settings/webdav_mount_guide_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Network drive section on Settings > Apps, under Files (#5442): whether the
/// drive is on, with the switch for an admin ([isAdmin]) and the state in
/// words for a member, and, while it is on, the account's device passwords
/// and the guide to connecting a computer or phone with the Quark's real
/// addresses and attached USB drives.
///
/// Owns a [NetworkDriveController] unless [controller] is injected by a
/// test, which may also inject the [devices] controller of the passwords
/// card.
class NetworkDriveSection extends StatefulWidget {
  /// Creates the section, using the real services unless controllers are
  /// given.
  const NetworkDriveSection({
    required this.isAdmin,
    this.controller,
    this.devices,
    super.key,
  });

  /// Whether the signed-in account is an admin, who gets the switch.
  final bool isAdmin;

  /// Injected for tests. Created and disposed here when null.
  final NetworkDriveController? controller;

  /// Injected for tests, for the device passwords card.
  final OpdsSetupController? devices;

  @override
  State<NetworkDriveSection> createState() => _NetworkDriveSectionState();
}

class _NetworkDriveSectionState extends State<NetworkDriveSection> {
  late final NetworkDriveController _controller =
      widget.controller ?? NetworkDriveController();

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
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final info = _controller.info;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingMd,
          children: [
            NetworkDriveSwitchCard(
              enabled: _controller.enabled,
              isLoading: _controller.isLoading,
              isWorking: _controller.isWorking,
              error: _controller.error,
              onRetry: info == null ? _controller.load : null,
              onChanged: widget.isAdmin && info != null
                  ? _controller.setEnabled
                  : null,
            ),
            if (info != null && info.enabled) ...[
              OpdsSetupSection(
                config: DeviceAppSetupConfig.networkDrive,
                controller: widget.devices,
              ),
              WebdavMountGuideCard(
                serverOrigin: info.addresses.isNotEmpty
                    ? info.addresses.first.origin
                    : (activeBaseUrl ?? ''),
                addresses: [
                  for (final address in info.addresses)
                    WebdavServerAddress(
                      label: address.label,
                      origin: address.origin,
                    ),
                ],
                username: info.username,
                drives: [
                  for (final serial in info.driveSerials)
                    WebdavDriveAddress(name: serial, serial: serial),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}
