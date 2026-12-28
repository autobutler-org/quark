import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/remote_access_notice.dart';
import 'package:quark/widgets/layout/remote_access_pause_banner.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart' show QuarkLoader;

/// The strip under the app bar for whatever this device's remote access needs
/// the user to know, and nothing when it needs nothing: that it is paused
/// ([RemoteAccessPauseBanner]), that the Quark is too old for this app
/// (#5792), that it moved to another connection
/// service and this device can follow, or that the connection service has
/// stopped answering (#5660).
///
/// Keys: those of [RemoteAccessPauseBanner], `quark_too_old_banner`,
/// `remote_access_update_banner`,
/// `remote_access_update_now` and `remote_access_service_banner`.
class RemoteAccessBanner extends StatelessWidget {
  /// Creates the banner for [controller], or the app's controller.
  const RemoteAccessBanner({this.controller, super.key});

  /// Where the state comes from. Null uses [ConnectionController.instance].
  final ConnectionController? controller;

  /// Whether [connection] has anything to say here.
  static bool isNeeded(ConnectionController connection) =>
      connection.quarkTooOld ||
      connection.remoteAccessPaused ||
      connection.remoteAccessUpdateReady ||
      connection.isUpdatingRemoteAccess ||
      connection.connectionServiceUnreachable;

  Future<void> _update(
    BuildContext context,
    ConnectionController connection,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final error = await connection.updateRemoteAccess();
    if (error == null) return;
    messenger?.showSnackBar(SnackBar(content: Text(error)));
  }

  @override
  Widget build(BuildContext context) {
    final connection = controller ?? ConnectionController.instance;
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) {
        if (connection.quarkTooOld) {
          return const RemoteAccessNotice(
            key: ValueKey('quark_too_old_banner'),
            icon: QuarkIcons.info_outline,
            message: Errors.quarkTooOldForApp,
          );
        }
        if (connection.remoteAccessPaused) {
          return RemoteAccessPauseBanner(controller: connection);
        }
        final isUpdating = connection.isUpdatingRemoteAccess;
        if (isUpdating || connection.remoteAccessUpdateReady) {
          return RemoteAccessNotice(
            key: const ValueKey('remote_access_update_banner'),
            icon: QuarkIcons.refresh,
            message: 'Your Quark switched to another connection service.',
            action: TextButton(
              key: const ValueKey('remote_access_update_now'),
              onPressed: isUpdating ? null : () => _update(context, connection),
              child: isUpdating
                  ? const QuarkLoader(size: 20)
                  : const Text('Update remote access now'),
            ),
          );
        }
        if (connection.connectionServiceUnreachable) {
          return const RemoteAccessNotice(
            key: ValueKey('remote_access_service_banner'),
            icon: QuarkIcons.cloud_off_outlined,
            message: Errors.connectionServiceUnreachable,
          );
        }
        return const SizedBox.shrink();
      },
    );
  }
}
