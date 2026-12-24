// cspell:ignore opds OPDS KOReader Kobo
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/opds_setup_controller.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The **Reading apps & e-readers** section on Settings > Account (#4921):
/// lists active `books:opds` device passwords, opens the add-device flow with
/// password confirmation and one-time reveal (including KOReader, Moon+ Reader,
/// and Kobo setup steps), and revokes individual devices after confirmation.
///
/// Owns an [OpdsSetupController] unless [controller] is injected by a test.
class OpdsSetupSection extends StatefulWidget {
  /// Creates the section, using the real service unless [controller] is given.
  const OpdsSetupSection({this.controller, super.key});

  /// Injected for tests. Created and disposed here when null.
  final OpdsSetupController? controller;

  @override
  State<OpdsSetupSection> createState() => _OpdsSetupSectionState();
}

class _OpdsSetupSectionState extends State<OpdsSetupSection> {
  late final OpdsSetupController _controller =
      widget.controller ?? OpdsSetupController();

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
              isWorking: _controller.isWorking,
              error: _controller.dialogError,
              onCancel: () => Navigator.of(ctx).pop(),
              onSubmit: (label, password) =>
                  _controller.createDevice(label: label, password: password),
            );
          }
          return OpdsSetupRevealDialog(
            credential: _controller.toRevealCredential(includePassword: true),
            onCopyAddress: (text) =>
                copyToClipboard(ctx, text, message: 'Catalog address copied'),
            onCopyUsername: (text) =>
                copyToClipboard(ctx, text, message: 'Username copied'),
            onCopyPassword: (text) => copyToClipboard(
              ctx,
              text,
              message: 'Reading app password copied',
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
        credential: _controller.toRevealCredential(includePassword: false),
        onCopyAddress: (text) =>
            copyToClipboard(ctx, text, message: 'Catalog address copied'),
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
      body:
          "That device won't be able to browse or download books from your "
          'Quark until you add it again.',
      keyPrefix: 'opds_setup_revoke',
      confirmLabel: 'Remove',
    );
    if (!confirmed || !mounted) return;
    await _controller.revokeDevice(parsedId);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => OpdsSetupSectionCard(
        devices: _controller.toDeviceItems(),
        isLoading: _controller.isLoading,
        isWorking: _controller.isWorking,
        error: _controller.error,
        onRetry: _controller.load,
        onAddDevice: _openAddFlow,
        onRemoveDevice: _confirmRemove,
        onShowGuides: _openGuides,
      ),
    );
  }
}
