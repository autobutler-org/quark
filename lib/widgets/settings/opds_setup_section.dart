// cspell:ignore opds OPDS KOReader Kobo
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/device_app_setup_config.dart';
import 'package:quark/controllers/opds_setup_controller.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One connected-apps section on Settings > Account: lists the active device
/// passwords of one scope, opens the add-device flow with password
/// confirmation and one-time reveal (including per-app setup steps), and
/// revokes individual devices after confirmation.
///
/// It is **Reading apps & e-readers** (`books:opds`, #4921) by default,
/// **Music player apps** (`music:subsonic`, #5424) with
/// [DeviceAppSetupConfig.musicApps], and the network drive's **Device
/// passwords** (#5442) with [DeviceAppSetupConfig.networkDrive], whose add
/// dialog also asks whether the device may change files or only view them.
///
/// Owns an [OpdsSetupController] unless [controller] is injected by a test.
class OpdsSetupSection extends StatefulWidget {
  /// Creates the section, using the real service unless [controller] is given.
  const OpdsSetupSection({
    this.config = DeviceAppSetupConfig.readingApps,
    this.controller,
    super.key,
  });

  /// Which kind of connected app the section manages. An injected
  /// [controller] carries its own, which wins.
  final DeviceAppSetupConfig config;

  /// Injected for tests. Created and disposed here when null.
  final OpdsSetupController? controller;

  @override
  State<OpdsSetupSection> createState() => _OpdsSetupSectionState();
}

class _OpdsSetupSectionState extends State<OpdsSetupSection> {
  late final OpdsSetupController _controller =
      widget.controller ?? OpdsSetupController(config: widget.config);

  DeviceAppSetupConfig get _config => _controller.config;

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

  Future<void> _openAddFlow() async {
    _controller.clearDialogState();
    await showDialog<void>(
      context: context,
      // A stray tap outside must not drop a one-time password shown once.
      barrierDismissible: false,
      builder: (ctx) => ListenableBuilder(
        listenable: _controller,
        builder: (ctx, _) {
          if (_controller.created == null) {
            return OpdsSetupCreateDialog(
              copy: _config.copy,
              accessOptions: _config.accessChoices,
              selectedAccess: _controller.access,
              onAccessChanged: _controller.selectAccess,
              isWorking: _controller.isWorking,
              error: _controller.dialogError,
              onCancel: () => Navigator.of(ctx).pop(),
              onSubmit: (label, password) =>
                  _controller.createDevice(label: label, password: password),
            );
          }
          return OpdsSetupRevealDialog(
            copy: _config.copy,
            credential: _controller.toRevealCredential(includePassword: true),
            onCopyAddress: (text) => copyToClipboard(
              ctx,
              text,
              message: _config.addressCopiedMessage,
            ),
            onCopyUsername: (text) =>
                copyToClipboard(ctx, text, message: 'Username copied'),
            onCopyPassword: (text) => copyToClipboard(
              ctx,
              text,
              message: _config.passwordCopiedMessage,
            ),
            copyUnavailableReason: clipboardUnavailableReason,
            onDone: () => Navigator.of(ctx).pop(),
          );
        },
      ),
    );
    _controller.clearDialogState();
  }

  Future<void> _openGuides() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => OpdsSetupRevealDialog(
        copy: _config.copy,
        credential: _controller.toRevealCredential(includePassword: false),
        onCopyAddress: (text) =>
            copyToClipboard(ctx, text, message: _config.addressCopiedMessage),
        onCopyUsername: (text) =>
            copyToClipboard(ctx, text, message: 'Username copied'),
        copyUnavailableReason: clipboardUnavailableReason,
        onDone: () => Navigator.of(ctx).pop(),
      ),
    );
  }

  Future<void> _confirmRemove(String id) async {
    final parsedId = int.tryParse(id);
    if (parsedId == null) return;
    OpdsDevicePassword? match;
    for (final d in _controller.devices) {
      if (d.id == parsedId) {
        match = d;
        break;
      }
    }
    final name = match?.label ?? 'this device';
    final confirmed = await confirmDestructive(
      context,
      title: 'Remove $name?',
      body: _config.removeBody,
      keyPrefix: '${_config.copy.keyPrefix}_revoke',
      confirmLabel: 'Remove',
    );
    if (!confirmed || !mounted) return;
    await _controller.revokeDevice(parsedId);
  }

  bool get _hasGuides =>
      _config.fallbackGuides.isNotEmpty ||
      (_controller.info?.guides.isNotEmpty ?? false);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => OpdsSetupSectionCard(
        copy: _config.copy,
        devices: _controller.toDeviceItems(),
        isLoading: _controller.isLoading,
        isWorking: _controller.isWorking,
        error: _controller.error,
        onRetry: _controller.load,
        onAddDevice: _openAddFlow,
        onRemoveDevice: _confirmRemove,
        onShowGuides: _hasGuides ? _openGuides : null,
      ),
    );
  }
}
