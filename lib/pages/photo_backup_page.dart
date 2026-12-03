import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_backup_controller.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Which of the account's devices have copied photos to the Quark, and
/// whether each one's photos are safely on it (#3569). A drill-down from
/// Photos at `/photos/backup`, so it has a back button rather than the
/// drawer.
///
/// It reports what uploads already did and starts none. Pull down to check
/// again. Removing a device asks first, since its count starts over if the
/// device comes back.
class PhotoBackupPage extends StatefulWidget {
  /// Creates the page.
  const PhotoBackupPage({super.key, this.controller});

  /// Overrides the controller, for a test. Null uses the real services.
  final PhotoBackupController? controller;

  @override
  State<PhotoBackupPage> createState() => _PhotoBackupPageState();
}

class _PhotoBackupPageState extends State<PhotoBackupPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final PhotoBackupController _controller =
      widget.controller ?? PhotoBackupController();

  @override
  Future<void> refresh() => _controller.load();

  Future<void> _forget(String id) async {
    final confirmed = await QuarkWidget.showDialog<bool>(
      context,
      useRootNavigator: true,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Remove this device from the list?',
        body:
            'The photos it copied stay on the Quark. If the device uploads '
            'again it comes back, counting from then.',
        keyPrefix: 'backup_device_forget',
        confirmLabel: 'Remove',
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed != true || !mounted) return;
    await _controller.forget(id);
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
        final error = _controller.error;
        return Scaffold(
          key: const ValueKey('photo_backup_page'),
          appBar: const ChromeAppBar(title: Text('Photo backup')),
          body: SafeArea(
            child: RefreshIndicator(
              onRefresh: manualRefresh,
              child: BackupDeviceList(
                devices: _controller.devices,
                isLoading: isInitialLoad,
                error: error == null
                    ? null
                    : Errors.message(error, _controller.errorAction),
                onForget: _forget,
                forgettingId: _controller.forgettingId,
              ),
            ),
          ),
        );
      },
    );
  }
}
